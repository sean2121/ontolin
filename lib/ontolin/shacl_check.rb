require "shacl"

module Ontolin
  # Checks the data of a project against its SHACL shapes (https://www.w3.org/TR/shacl/):
  # is a required value there, does it have the right datatype, is it one of the allowed terms.
  #
  # The shapes are the sh:NodeShape and sh:PropertyShape terms of the project, in any of its files;
  # the data is the whole project. The validation itself is done by the shacl gem.
  class ShaclCheck
    SHAPE_TYPES = [SH.NodeShape, SH.PropertyShape].freeze
    COMPONENT = /ConstraintComponent\z/
    SHAPE_NAMES = "urn:ontolin:shape:".freeze

    def initialize(project)
      @project = project
      @graph = project.graph
    end

    # Every result of the validation, errors first. Empty when the project has no shapes.
    # Computed once for a state of the ontologies.
    def issues
      @project.memo(:shacl_issues) do
        shape_nodes.empty? ? [] : validate.sort_by { |issue| issue.level == :error ? 0 : 1 }
      end
    end

    def issues_about(term)
      issues.select { |issue| issue.terms.include?(term) }
    end

    private

    def shape_nodes
      @shape_nodes ||= SHAPE_TYPES.flat_map { |type| @graph.query({ predicate: RDF.type, object: type }).map(&:subject) }.uniq
    end

    def validate
      report = SHACL.get_shapes(shapes_repository).execute(data_repository)
      report.results.map { |result| issue(result) }
    rescue SHACL::Error, ArgumentError, TypeError, NoMethodError => e
      # A shape the gem cannot read stops the whole validation: say so instead of showing nothing.
      [Issue.new(level: :error, rule: "sh:shapes", title: "Shapes that cannot be read", terms: [], message: "The SHACL shapes could not be read: #{e.message}")]
    end

    # The statements of the shapes: what is said about each shape, and about the blank nodes below it.
    def shapes_repository
      statements = shape_nodes.flat_map do |shape|
        own = @graph.query({ subject: shape }).to_a
        own + own.flat_map { |statement| ClassExpression.statements_below(@graph, statement.object) }
      end
      RDF::Repository.new.insert(*statements.uniq.map { |statement| with_named_property_shapes(statement) })
    end

    # A property shape is usually a blank node, and the gem reports it under a name of its own making.
    # Handing it over under an IRI lets a result be traced back to its shape here.
    def with_named_property_shapes(statement)
      property_shapes = (@property_shapes ||= @graph.query({ predicate: SH.property }).map(&:object).select(&:node?))
      terms = statement.to_a.map { |term| property_shapes.include?(term) ? RDF::URI("#{SHAPE_NAMES}#{term.id}") : term }
      RDF::Statement(*terms)
    end

    # The shape a result is about, as the graph has it.
    def shape_of(result)
      name = result.shape.to_s
      name.start_with?(SHAPE_NAMES) ? @property_shapes.find { |node| node.id == name.delete_prefix(SHAPE_NAMES) } : result.shape
    end

    # The data, with the types that follow from rdfs:subClassOf: SHACL counts a member of a subclass
    # as a member of the class (a :Corporation is checked by the shape of :Customer), the gem does not.
    def data_repository
      statements = @graph.statements
      RDF::Repository.new.insert(*statements, *inherited_types(statements))
    end

    def inherited_types(statements)
      parents = Hash.new { |hash, klass| hash[klass] = [] }
      statements.each { |statement| parents[statement.subject] << statement.object if statement.predicate == RDFS.subClassOf && statement.object.uri? }
      typed = statements.select { |statement| statement.predicate == RDF.type && parents.key?(statement.object) }
      typed.flat_map do |statement|
        ancestors(statement.object, parents).map { |klass| RDF::Statement(statement.subject, RDF.type, klass) }
      end
    end

    def ancestors(klass, parents)
      found = []
      queue = parents.fetch(klass, []).dup
      while (above = queue.shift)
        next if found.include?(above)
        found << above
        queue.concat(parents.fetch(above, []))
      end
      found
    end

    def issue(result)
      name = result.component.to_s[/[^#]+\z/].sub(COMPONENT, "")
      rule = "sh:#{name[0].downcase}#{name[1..]}"
      level = result.resultSeverity == SH.Violation ? :error : :warning
      terms = [result.focus, result.path].compact.select(&:uri?)
      Issue.new(level: level, rule: rule, title: "Data that breaks #{rule}", terms: terms, message: message(result, rule))
    end

    def name(term)
      return "?" if term.nil?
      return term.inspect_literal if term.literal?
      term.uri? ? @project.compact(term) : "a value without a name"
    end

    def parameter(result, predicate)
      shape = shape_of(result)
      shape && @graph.query({ subject: shape, predicate: predicate }).first&.object
    end

    # What is wrong, in words. A message the shape gives (sh:message) is used as it is.
    def message(result, rule)
      own = parameter(result, SH.message)
      return "#{name(result.focus)}: #{own}" if own
      about = result.path ? "#{name(result.focus)} #{name(result.path)}" : name(result.focus)
      value = result.value ? name(result.value) : nil
      case rule
      when "sh:minCount" then "#{about}: at least #{parameter(result, SH.minCount)} needed, #{count(result)} given"
      when "sh:maxCount" then "#{about}: at most #{parameter(result, SH.maxCount)} allowed, #{count(result)} given"
      when "sh:datatype" then "#{about}: #{value} is not a #{name(parameter(result, SH.datatype))}"
      when "sh:class" then "#{about}: #{value} is not a #{name(parameter(result, SH[:class]))}"
      when "sh:in" then "#{about}: #{value} is not one of the allowed values"
      when "sh:pattern" then "#{about}: #{value} does not match #{parameter(result, SH.pattern)}"
      else "#{about}: #{[value, result.message].compact.join(' ')} (#{rule})"
      end
    end

    def count(result)
      @graph.query({ subject: result.focus, predicate: result.path }).size
    end
  end
end
