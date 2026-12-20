require "caxlsx"
require "roo"

module Ontolin
  # A taxonomy as an Excel workbook, for people who keep their terms in Excel.
  #
  # Sheet "Concepts" has one row per concept, sheet "Schemes" one row per concept scheme:
  #
  #   id          prefLabel@en   prefLabel@ja   altLabel@en    broader    inScheme
  #   :NetRevenue Net revenue    純売上          Net sales      :Revenue   :Finance
  #
  # The first column is the id; the others are named after COLUMNS, text columns with "@language".
  # A cell of an altLabel or hiddenLabel column holds one value per line; a cell of a term column
  # holds ids separated by commas.
  #
  # Importing makes the vocabulary say what the workbook says, for the rows and columns the workbook has:
  # a cell replaces the values of that property (an empty cell removes them), a row with an unknown id
  # adds a concept. Rows and columns that are not in the workbook are left as they are; nothing is deleted
  # because its row is missing.
  module Spreadsheet
    # kind: :text    one value per language
    #       :texts   several values per language, one per line
    #       :terms   other terms, by id
    # inverse: the property that says the same from the other side (:B skos:narrower :A for :A skos:broader :B)
    Column = Struct.new(:name, :predicate, :kind, :inverse)

    COLUMNS = [
      Column.new("prefLabel", SKOS.prefLabel, :text),
      Column.new("altLabel", SKOS.altLabel, :texts),
      Column.new("hiddenLabel", SKOS.hiddenLabel, :texts),
      Column.new("definition", SKOS.definition, :text),
      Column.new("scopeNote", SKOS.scopeNote, :text),
      Column.new("notation", SKOS.notation, :text),
      Column.new("label", RDFS.label, :text),
      Column.new("title", RDF::URI("http://purl.org/dc/terms/title"), :text),
      Column.new("broader", SKOS.broader, :terms, SKOS.narrower),
      Column.new("related", SKOS.related, :terms, SKOS.related),
      Column.new("inScheme", SKOS.inScheme, :terms),
      Column.new("topConceptOf", SKOS.topConceptOf, :terms, SKOS.hasTopConcept),
      Column.new("exactMatch", SKOS.exactMatch, :terms),
      Column.new("closeMatch", SKOS.closeMatch, :terms),
      Column.new("broadMatch", SKOS.broadMatch, :terms),
      Column.new("narrowMatch", SKOS.narrowMatch, :terms),
      Column.new("relatedMatch", SKOS.relatedMatch, :terms)
    ].freeze

    # Sheet name => the type of the terms it lists.
    SHEETS = { "Concepts" => SKOS.Concept, "Schemes" => SKOS.ConceptScheme }.freeze
    # The columns of a sheet that has no rows yet.
    TEMPLATE = { "Concepts" => %w[id prefLabel@en altLabel@en definition@en broader inScheme], "Schemes" => %w[id prefLabel@en] }.freeze
    ID = "id".freeze
    MIME_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze

    # "prefLabel@en" for a text column in a language; the plain name otherwise.
    def self.header(column, language)
      language.to_s.empty? ? column.name : "#{column.name}@#{language}"
    end

    class Export
      # terms: { "Concepts" => [IRI, ...], "Schemes" => [IRI, ...] }
      def initialize(project, terms)
        @project = project
        @graph = project.graph
        @terms = terms
      end

      # The workbook, as the bytes of an .xlsx file.
      def to_xlsx
        package = Axlsx::Package.new
        SHEETS.each_key do |name|
          rows = @terms.fetch(name, []).map { |term| row(term) }.sort_by { |cells| cells[ID] }
          headers = rows.empty? ? TEMPLATE.fetch(name) : headers_of(rows)
          package.workbook.add_worksheet(name: name) do |sheet|
            sheet.add_row(headers, types: [:string] * headers.size)
            rows.each { |cells| sheet.add_row(headers.map { |header| cells[header] }, types: [:string] * headers.size) }
          end
        end
        package.to_stream.read
      end

      private

      # { "id" => ":NetRevenue", "prefLabel@en" => "Net revenue", "broader" => ":Revenue" }
      def row(term)
        cells = { ID => @project.compact(term) }
        COLUMNS.each do |column|
          column.kind == :terms ? add_terms(cells, term, column) : add_texts(cells, term, column)
        end
        cells
      end

      def add_texts(cells, term, column)
        literals = @graph.query({ subject: term, predicate: column.predicate }).map(&:object).select(&:literal?)
        literals.group_by { |literal| literal.language.to_s }.each do |language, values|
          cells[Spreadsheet.header(column, language)] = values.map(&:to_s).sort.join("\n")
        end
      end

      def add_terms(cells, term, column)
        others = @graph.query({ subject: term, predicate: column.predicate }).map(&:object)
        others += @graph.query({ predicate: column.inverse, object: term }).map(&:subject) if column.inverse
        ids = others.select(&:uri?).uniq.map { |other| @project.compact(other) }.sort
        cells[column.name] = ids.join(", ") if ids.any?
      end

      # The id, then the columns in use, in the order of COLUMNS and by language.
      def headers_of(rows)
        used = rows.flat_map(&:keys).uniq - [ID]
        order = COLUMNS.map(&:name)
        [ID] + used.sort_by { |header| [order.index(header.split("@").first), header] }
      end
    end

    class Import
      Result = Struct.new(:rows, :created, :added, :removed, keyword_init: true)

      # project: where the rows go (new ids without a prefix go to its main ontology); path: an .xlsx file.
      def initialize(project, path)
        @project = project
        @graph = project.graph
        @path = path
        @add = []
        @remove = []
        @result = Result.new(rows: 0, created: 0, added: 0, removed: 0)
      end

      # Reads the workbook and writes what differs, as one edit (one Undo takes it back). Returns the counts.
      def run
        workbook = open_workbook
        sheets = SHEETS.select { |name, _| workbook.sheets.include?(name) }
        sheets = { workbook.sheets.first => SKOS.Concept } if sheets.empty?
        sheets.each { |name, type| read_sheet(name, workbook.sheet(name).to_a, type) }
        write
        @result
      end

      private

      def open_workbook
        Roo::Excelx.new(@path, file_warning: :ignore) # an upload is a temporary file under any name
      rescue TypeError, ArgumentError, IOError, Zip::Error => e
        raise Error, "this is not an Excel workbook (.xlsx): #{e.message}"
      end

      def read_sheet(name, rows, type)
        return if rows.empty?
        headers = rows.first.map { |cell| text_of(cell) }
        id_at = headers.index { |header| header.casecmp?(ID) }
        raise Error, "sheet #{name} has no id column" unless id_at
        columns = headers.map { |header| header.casecmp?(ID) || header.empty? ? nil : column_for(name, header) }
        rows.drop(1).each_with_index do |cells, index|
          id = text_of(cells[id_at])
          next if id.empty?
          read_row(cells, columns, id, type)
        rescue Error => e
          raise Error, "sheet #{name}, row #{index + 2}: #{e.message}"
        end
      end

      # [column, language] for a header such as "prefLabel@en".
      def column_for(sheet, header)
        name, language = header.split("@", 2)
        column = COLUMNS.find { |known| known.name.casecmp?(name.strip) }
        raise Error, "sheet #{sheet} has an unknown column #{header.inspect}; the columns are #{COLUMNS.map(&:name).join(', ')}" unless column
        raise Error, "column #{header.inspect} lists terms and takes no language" if language && column.kind == :terms
        [column, language.to_s.strip]
      end

      def read_row(cells, columns, id, type)
        subject = @project.resolve(id)
        @result.rows += 1
        unless @graph.has_statement?(RDF::Statement(subject, RDF.type, type))
          @add << RDF::Statement(subject, RDF.type, type)
          @result.created += 1
        end
        columns.each_with_index do |(column, language), index|
          next unless column
          cell = text_of(cells[index])
          column.kind == :terms ? set_terms(subject, column, cell) : set_texts(subject, column, language, cell)
        end
      end

      # A cell as text: Excel hands a typed 12 over as the number 12.0.
      def text_of(cell)
        cell = cell.to_i if cell.is_a?(Float) && cell == cell.to_i
        cell.to_s.gsub("\r\n", "\n").strip
      end

      def set_texts(subject, column, language, cell)
        wanted = column.kind == :texts ? cell.split("\n").map(&:strip).reject(&:empty?) : [cell].reject(&:empty?)
        current = @graph.query({ subject: subject, predicate: column.predicate }).select do |statement|
          statement.object.literal? && statement.object.language.to_s == language
        end
        @remove.concat(current.reject { |statement| wanted.include?(statement.object.to_s) })
        missing = wanted - current.map { |statement| statement.object.to_s }
        missing.each do |text|
          literal = language.empty? ? RDF::Literal.new(text) : RDF::Literal.new(text, language: language.to_sym)
          @add << RDF::Statement(subject, column.predicate, literal)
        end
      end

      def set_terms(subject, column, cell)
        wanted = cell.split(/[\s,;]+/).reject(&:empty?).map { |id| @project.resolve(id) }
        stated = @graph.query({ subject: subject, predicate: column.predicate }).select { |statement| statement.object.uri? }
        from_other_side = column.inverse ? @graph.query({ predicate: column.inverse, object: subject }).to_a : []
        @remove.concat(stated.reject { |statement| wanted.include?(statement.object) })
        @remove.concat(from_other_side.reject { |statement| wanted.include?(statement.subject) })
        missing = wanted - stated.map(&:object) - from_other_side.map(&:subject)
        missing.each { |other| @add << RDF::Statement(subject, column.predicate, other) }
      end

      def write
        @add.uniq!
        @remove.uniq!
        refusal = @project.refusal(@add, @remove)
        raise Error, refusal if refusal
        @result.added = @add.size
        @result.removed = @remove.size
        @project.commit([[@add, @remove]]) if @add.any? || @remove.any?
      end
    end
  end
end
