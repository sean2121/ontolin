module Ontolin
  module Ops
    # What the data of a class must look like, written as SHACL: how many values a property has
    # and what they are. The constraint is a property shape of the node shape that targets the class;
    # a class without a shape gets one, named after it (:Customer -> :CustomerShape).
    class Constraints < Builder
      ACTIONS = %w[set_constraint remove_constraint].freeze
      CARDINALITY = /\A(\d+)\.\.(\d+|\*)\z/

      def build
        mention_subject
        @path = term("property")
        @shapes = Shapes.new(@graph)
        action == "set_constraint" ? set_constraint : remove_constraint
      end

      private

      def existing
        @shapes.constraints_of(subject).select { |constraint| constraint.path == @path }
      end

      # Replaces what the shapes of the class say about the property.
      def set_constraint
        min, max = cardinality
        type = @project.resolve(@op["range"])
        fail!("say how many values (1..1, 0..1, 1..*) or what they are (xsd:date, a class)") unless min || max || type
        existing.each { |constraint| remove_property_shape(constraint) }
        shape = node_shape
        node = ClassExpression.new_node
        add(shape, SH.property, node)
        add(node, SH.path, mention(@path))
        add(node, SH.minCount, RDF::Literal.new(min)) if min
        add(node, SH.maxCount, RDF::Literal.new(max)) if max
        add(node, datatype?(type) ? SH.datatype : SH[:class], mention(type)) if type
      end

      def remove_constraint
        found = existing
        fail!("#{name(subject)} has no constraint on #{name(@path)}") if found.empty?
        found.each { |constraint| remove_property_shape(constraint) }
      end

      def remove_property_shape(constraint)
        remove(*@graph.query({ predicate: SH.property, object: constraint.node }).to_a)
        remove(*ClassExpression.statements_below(@graph, constraint.node))
      end

      # [min, max] from "1..1", "0..1", "1..*"; nil where the text sets no limit.
      def cardinality
        text = @op["text"]
        return [nil, nil] unless text
        match = text.delete(" ").match(CARDINALITY) or fail!("write how many values as min..max: 1..1, 0..1, 1..*")
        min = match[1].to_i
        max = match[2] == "*" ? nil : match[2].to_i
        fail!("the most (#{max}) is less than the least (#{min})") if max && max < min
        [min.zero? ? nil : min, max]
      end

      def datatype?(type)
        type.to_s.start_with?(XSD.to_s) || type == RDFS.Literal || type == RDF.langString
      end

      # The node shape of the class: the one it has, else a new one.
      def node_shape
        shape = @shapes.node_shapes_of(subject).first
        return shape if shape
        shape = RDF::URI("#{subject}Shape")
        add(shape, RDF.type, SH.NodeShape)
        add(shape, SH.targetClass, subject)
        shape
      end
    end
  end
end
