module Ontolin
  # Reads the SHACL shapes of a graph: which node shapes are about a class, and what their property shapes ask for.
  #
  #   :CustomerShape a sh:NodeShape ; sh:targetClass :Customer ;
  #     sh:property [ sh:path :name ; sh:minCount 1 ; sh:maxCount 1 ; sh:datatype xsd:string ] .
  #
  # reads as one constraint of :Customer: path :name, cardinality "1..1", type xsd:string.
  class Shapes
    # node: the property shape; path: the property it is about; min, max: numbers or nil;
    # type: the datatype or class the values have, or nil.
    Constraint = Struct.new(:node, :path, :min, :max, :type, keyword_init: true) do
      # "1..1", "0..1", "1..*": how many values, as UML writes it.
      def cardinality
        "#{min || 0}..#{max || '*'}"
      end
    end

    def initialize(graph)
      @graph = graph
    end

    # The node shapes whose instances are the members of a class: by sh:targetClass, or the class itself being a shape.
    def node_shapes_of(klass)
      shapes = @graph.query({ predicate: SH.targetClass, object: klass }).map(&:subject)
      shapes << klass if @graph.has_statement?(RDF::Statement(klass, RDF.type, SH.NodeShape))
      shapes.uniq
    end

    # The constraints on single properties that the shapes of a class state.
    def constraints_of(klass)
      node_shapes_of(klass).flat_map { |shape| constraints_in(shape) }
    end

    def constraints_in(shape)
      property_shapes = @graph.query({ subject: shape, predicate: SH.property }).map(&:object)
      property_shapes.filter_map { |node| constraint(node) }
    end

    private

    def one(subject, predicate)
      @graph.query({ subject: subject, predicate: predicate }).first&.object
    end

    # nil for a property shape whose path is not one property (a sequence, an inverse path).
    def constraint(node)
      path = one(node, SH.path)
      return nil unless path&.uri?
      Constraint.new(node: node, path: path, min: one(node, SH.minCount)&.to_s&.to_i, max: one(node, SH.maxCount)&.to_s&.to_i,
                     type: one(node, SH.datatype) || one(node, SH[:class]))
    end
  end
end
