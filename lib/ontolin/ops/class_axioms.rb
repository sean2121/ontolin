module Ontolin
  module Ops
    # What a class description states: its superclasses, the classes it is equivalent to and disjoint with.
    # Each is a named class (target) or a class expression in Manchester syntax (text).
    class ClassAxioms < Builder
      PREDICATES = {
        "subclass_of" => RDFS.subClassOf,
        "equivalent_class" => OWL.equivalentClass,
        "disjoint_with" => OWL.disjointWith
      }.freeze
      # Stated once, they hold in both directions.
      SYMMETRIC = [OWL.equivalentClass, OWL.disjointWith].freeze
      ALL_DISJOINT = RDF::URI("#{OWL}AllDisjointClasses")
      MEMBERS = RDF::URI("#{OWL}members")
      ACTIONS = (PREDICATES.keys.flat_map { |name| ["add_#{name}", "remove_#{name}"] } + ["replace_class_expression"]).freeze

      def build
        mention_subject
        if action == "replace_class_expression"
          predicate = PREDICATES.values.find { |known| known == @project.resolve(@op["property"]) }
          fail!("property is rdfs:subClassOf, owl:equivalentClass or owl:disjointWith") unless predicate
          remove_expression(predicate, parse(@op["old_text"] || fail!("old_text is required")))
          add_expression(predicate, parse(@op["text"] || fail!("text is required")))
        elsif action.start_with?("add_")
          add_expression(PREDICATES.fetch(action.delete_prefix("add_")), given_expression)
        else
          remove_expression(PREDICATES.fetch(action.delete_prefix("remove_")), given_expression)
        end
      end

      private

      def parse(text)
        ClassExpression.parse(@project, text)
      end

      # The expression the op names: a class in target, or Manchester syntax in text.
      def given_expression
        return target if @op["target"]
        parse(@op["text"] || fail!("target (a class) or text (a class expression) is required"))
      end

      def add_expression(predicate, expression)
        fail!("#{name(subject)} cannot be related to itself") if expression == subject
        fail!("#{name(subject)} is a subclass of owl:Thing already") if predicate == RDFS.subClassOf && expression == OWL.Thing
        caution("#{name(subject)} already states this") if matching(predicate, expression).any?
        writer = ClassExpression::Writer.new(@graph)
        add(subject, predicate, writer.write(expression))
        writer.statements.each do |statement|
          @change.add << statement
          mention(statement.object)
        end
        mention(expression) if expression.is_a?(RDF::URI)
      end

      def remove_expression(predicate, expression)
        found = matching(predicate, expression)
        found += disjoint_group_changes(expression) if predicate == OWL.disjointWith && expression.is_a?(RDF::URI)
        fail!("#{name(subject)} does not state this") if found.empty?
        remove(*found)
      end

      # The statements that say subject --predicate--> expression, with the blank nodes of the expression.
      def matching(predicate, expression)
        reader = ClassExpression::Reader.new(@graph)
        found = []
        @graph.query({ subject: subject, predicate: predicate }).each do |statement|
          next unless reader.read(statement.object) == expression
          found << statement
          found.concat(ClassExpression.statements_below(@graph, statement.object))
        end
        if SYMMETRIC.include?(predicate) && expression.is_a?(RDF::URI)
          found.concat(stated(expression, predicate, subject))
        end
        found
      end

      # owl:AllDisjointClasses states three or more classes as mutually disjoint in one list (Protégé writes it so).
      # Taking "A disjoint with B" back takes A out of each such list that has both; A stays disjoint with the others.
      # Returns the statements to remove; what replaces them is added to the change.
      def disjoint_group_changes(other)
        removed = []
        @graph.query({ predicate: RDF.type, object: ALL_DISJOINT }).each do |group|
          members = disjoint_members(group.subject)
          next unless members.include?(subject) && members.include?(other)
          removed << group
          removed.concat(ClassExpression.statements_below(@graph, group.subject))
          rest = members - [subject]
          add_disjoint_group(rest) if rest.size > 1
          (rest - [other]).each { |member| add(subject, OWL.disjointWith, member) }
        end
        removed.uniq
      end

      def disjoint_members(group)
        head = objects(group, MEMBERS).first
        members = []
        while head && head != RDF.nil && members.size < 10_000
          members.concat(objects(head, RDF.first))
          head = objects(head, RDF.rest).first
        end
        members
      end

      def add_disjoint_group(members)
        return add(members[0], OWL.disjointWith, members[1]) if members.size == 2
        group = ClassExpression.new_node
        cells = members.map { ClassExpression.new_node }
        add(group, RDF.type, ALL_DISJOINT)
        add(group, MEMBERS, cells.first)
        members.each_with_index do |member, index|
          add(cells[index], RDF.first, member)
          add(cells[index], RDF.rest, cells[index + 1] || RDF.nil)
        end
      end
    end
  end
end
