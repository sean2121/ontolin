require "securerandom"

module Ontolin
  # OWL class expressions written in Manchester syntax, as the class description shows them:
  #
  #   hasTopping some CheeseTopping
  #   Pizza and (hasTopping min 2 CheeseTopping)
  #   not (hasBase only (ThinBase or DeepPanBase))
  #
  # Parser  reads the text into a small tree (the structs below; a named class is its IRI).
  # Writer  turns that tree into the blank-node statements OWL keeps it as.
  # Reader  reads those statements back into the same tree, to find an expression that is already stated.
  #
  # Not covered: datatype restrictions with facets (xsd:integer[>= 18]) and lists of literals.
  module ClassExpression
    # "A and B" (word "and") or "A or B" (word "or")
    Junction = Struct.new(:word, :parts)
    # "not A"
    Complement = Struct.new(:of)
    # "{Italy, France}"
    OneOf = Struct.new(:members)
    # "hasTopping some CheeseTopping": word is some, only, value, Self, min, max or exactly.
    # number is set for min, max and exactly; filler is a class expression, or the value of "value".
    Restriction = Struct.new(:property, :inverse, :word, :number, :filler)

    CARDINALITY = {
      "min" => [OWL.minCardinality, OWL.minQualifiedCardinality],
      "max" => [OWL.maxCardinality, OWL.maxQualifiedCardinality],
      "exactly" => [OWL.cardinality, OWL.qualifiedCardinality]
    }.freeze
    RESTRICTION_WORDS = (%w[some only value Self] + CARDINALITY.keys).freeze
    KEYWORDS = (%w[and or not inverse] + RESTRICTION_WORDS).freeze

    module_function

    # The expression a text stands for: an IRI for a named class, else one of the structs.
    def parse(project, text)
      Parser.new(project, text).parse
    end

    # Every statement of the blank-node structure that starts at a node.
    def statements_below(graph, node, seen = [])
      return [] unless node.node? && !seen.include?(node)
      seen << node
      own = graph.query({ subject: node }).to_a
      own + own.flat_map { |statement| statements_below(graph, statement.object, seen) }
    end

    def new_node
      RDF::Node.new("n#{SecureRandom.hex(8)}")
    end

    class Parser
      TOKEN = /"(?:[^"\\]|\\.)*"(?:@[A-Za-z-]+|\^\^[^\s(){},]+)?|<[^>\s]+>|[(){},]|[^\s(){},]+/
      ENDS_AN_EXPRESSION = [nil, ")", "}", ",", "and", "or"].freeze

      def initialize(project, text)
        @project = project
        @tokens = text.to_s.scan(TOKEN)
      end

      def parse
        raise Error, "the class expression is empty" if @tokens.empty?
        expression = union
        raise Error, "unexpected #{@tokens.first.inspect} in the class expression" unless @tokens.empty?
        expression
      end

      private

      def peek
        @tokens.first
      end

      def take
        @tokens.shift
      end

      def accept(word)
        return false unless peek == word
        take
        true
      end

      def expect(word)
        raise Error, "expected #{word.inspect} but found #{peek ? peek.inspect : 'the end'}" unless accept(word)
      end

      # A or B or C
      def union
        parts = [intersection]
        parts << intersection while accept("or")
        parts.size == 1 ? parts.first : Junction.new("or", parts)
      end

      # A and B and C
      def intersection
        parts = [primary]
        parts << primary while accept("and")
        parts.size == 1 ? parts.first : Junction.new("and", parts)
      end

      def primary
        return Complement.new(primary) if accept("not")
        return grouped if accept("(")
        return OneOf.new(members) if accept("{")
        return restriction(property_name, true) if accept("inverse")
        name = take_name("a class or a property")
        RESTRICTION_WORDS.include?(peek) ? restriction(name, false) : name
      end

      def grouped
        expression = union
        expect(")")
        expression
      end

      # The individuals between { and }
      def members
        list = [value]
        list << value while accept(",")
        expect("}")
        list
      end

      # The property after "inverse", with or without parentheses.
      def property_name
        return take_name("a property") unless accept("(")
        name = take_name("a property")
        expect(")")
        name
      end

      def restriction(property, inverse)
        word = take
        raise Error, "expected some, only, value, min, max, exactly or Self after the property" unless RESTRICTION_WORDS.include?(word)
        case word
        when "some", "only" then Restriction.new(property, inverse, word, nil, primary)
        when "value" then Restriction.new(property, inverse, word, nil, value)
        when "Self" then Restriction.new(property, inverse, word, nil, nil)
        else cardinality(property, inverse, word)
        end
      end

      def cardinality(property, inverse, word)
        number = take
        raise Error, "expected a number after #{word}" unless number.to_s.match?(/\A\d+\z/)
        filler = ENDS_AN_EXPRESSION.include?(peek) ? nil : primary
        Restriction.new(property, inverse, word, number.to_i, filler)
      end

      def take_name(what)
        token = take
        raise Error, "expected #{what} but found #{token ? token.inspect : 'the end'}" if token.nil? || token.match?(/\A[(){},"]/)
        raise Error, "expected #{what} but found the keyword #{token}" if KEYWORDS.include?(token)
        @project.resolve(token)
      end

      # An individual, or a literal: "text", "text"@en, "2026-01-01"^^xsd:date, 42, 1.5, true
      def value
        token = peek
        return quoted(take) if token.to_s.start_with?('"')
        return RDF::Literal.new(take.to_i) if token.to_s.match?(/\A[+-]?\d+\z/)
        return RDF::Literal.new(take, datatype: XSD.decimal) if token.to_s.match?(/\A[+-]?\d*\.\d+\z/)
        return RDF::Literal.new(take == "true") if %w[true false].include?(token)
        take_name("an individual or a value")
      end

      def quoted(token)
        match = token.match(/\A"((?:[^"\\]|\\.)*)"(?:@([A-Za-z-]+)|\^\^(.+))?\z/m)
        raise Error, "the quoted value #{token} is not closed" unless match
        text = match[1].gsub(/\\(.)/, '\1')
        return RDF::Literal.new(text, language: match[2].to_sym) if match[2]
        return RDF::Literal.new(text, datatype: @project.resolve(match[3])) if match[3]
        RDF::Literal.new(text)
      end
    end

    # Writes an expression as statements. write returns the term that stands for the expression
    # (the IRI of a named class, else a new blank node); the statements are collected in #statements.
    class Writer
      attr_reader :statements

      # graph: where to look up whether a property is a datatype property.
      def initialize(graph)
        @graph = graph
        @statements = []
      end

      def write(expression)
        case expression
        when Junction then junction(expression)
        when Complement then typed_node(OWL.Class, OWL.complementOf => write(expression.of))
        when OneOf then typed_node(OWL.Class, OWL.oneOf => list(expression.members))
        when Restriction then restriction(expression)
        else expression
        end
      end

      private

      def state(subject, predicate, object)
        @statements << RDF::Statement(subject, predicate, object)
      end

      def typed_node(type, values)
        node = ClassExpression.new_node
        state(node, RDF.type, type)
        values.each { |predicate, object| state(node, predicate, object) }
        node
      end

      def junction(expression)
        predicate = expression.word == "and" ? OWL.intersectionOf : OWL.unionOf
        typed_node(OWL.Class, predicate => list(expression.parts.map { |part| write(part) }))
      end

      # An RDF list (rdf:first / rdf:rest) of terms; returns its head.
      def list(terms)
        head = RDF.nil
        terms.reverse_each do |term|
          cell = ClassExpression.new_node
          state(cell, RDF.first, term)
          state(cell, RDF.rest, head)
          head = cell
        end
        head
      end

      def restriction(expression)
        property = expression.property
        property = typed_node(OWL.ObjectProperty, OWL.inverseOf => property) if expression.inverse
        typed_node(OWL.Restriction, { OWL.onProperty => property }.merge(constraint(expression)))
      end

      def constraint(expression)
        case expression.word
        when "some" then { OWL.someValuesFrom => write(expression.filler) }
        when "only" then { OWL.allValuesFrom => write(expression.filler) }
        when "value" then { OWL.hasValue => expression.filler }
        when "Self" then { OWL.hasSelf => RDF::Literal.new(true) }
        else cardinality(expression)
        end
      end

      def cardinality(expression)
        plain, qualified = CARDINALITY.fetch(expression.word)
        number = RDF::Literal.new(expression.number.to_s, datatype: XSD.nonNegativeInteger)
        return { plain => number } if expression.filler.nil?
        on = data_range?(expression) ? OWL.onDataRange : OWL.onClass
        { qualified => number, on => write(expression.filler) }
      end

      # "hasAge exactly 1 xsd:integer" counts values of a datatype, not members of a class.
      def data_range?(expression)
        filler = expression.filler
        return true if filler.is_a?(RDF::URI) && (filler.to_s.start_with?(XSD.to_s) || filler == RDFS.Literal)
        @graph.has_statement?(RDF::Statement(expression.property, RDF.type, OWL.DatatypeProperty))
      end
    end

    # Reads the statements of a class expression back into the structs. Returns nil for what Parser cannot produce.
    class Reader
      def initialize(graph)
        @graph = graph
      end

      def read(term, depth = 0)
        return term unless term.node?
        return nil if depth > 50
        if (head = one(term, OWL.intersectionOf)) then Junction.new("and", read_list(head, depth))
        elsif (head = one(term, OWL.unionOf)) then Junction.new("or", read_list(head, depth))
        elsif (other = one(term, OWL.complementOf)) then Complement.new(read(other, depth + 1))
        elsif (head = one(term, OWL.oneOf)) then OneOf.new(list(head))
        elsif (property = one(term, OWL.onProperty)) then restriction(term, property, depth)
        end
      end

      private

      def one(subject, predicate)
        @graph.query({ subject: subject, predicate: predicate }).first&.object
      end

      def list(head)
        items = []
        while head && head != RDF.nil && items.size < 1000
          first = one(head, RDF.first)
          items << first if first
          head = one(head, RDF.rest)
        end
        items
      end

      def read_list(head, depth)
        list(head).map { |item| read(item, depth + 1) }
      end

      def restriction(node, property, depth)
        inverse = property.node?
        property = one(property, OWL.inverseOf) if inverse
        return nil unless property
        if (filler = one(node, OWL.someValuesFrom)) then Restriction.new(property, inverse, "some", nil, read(filler, depth + 1))
        elsif (filler = one(node, OWL.allValuesFrom)) then Restriction.new(property, inverse, "only", nil, read(filler, depth + 1))
        elsif (value = one(node, OWL.hasValue)) then Restriction.new(property, inverse, "value", nil, value)
        elsif one(node, OWL.hasSelf) then Restriction.new(property, inverse, "Self", nil, nil)
        else cardinality(node, property, inverse, depth)
        end
      end

      def cardinality(node, property, inverse, depth)
        CARDINALITY.each do |word, predicates|
          number = predicates.filter_map { |predicate| one(node, predicate) }.first
          next unless number
          filler = one(node, OWL.onClass) || one(node, OWL.onDataRange)
          return Restriction.new(property, inverse, word, number.to_s.to_i, filler && read(filler, depth + 1))
        end
        nil
      end
    end
  end
end
