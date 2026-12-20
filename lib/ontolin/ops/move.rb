module Ontolin
  module Ops
    # A term dragged in a tree from under one term to under another, as the ops that say so:
    # it leaves where it was (from; nil for a term at the top) and arrives under the other (to).
    #
    #   a concept:  under a concept it gets that concept as broader; on a scheme it becomes a top concept of it
    #   a class:    under a class it becomes its subclass; on owl:Thing it only leaves where it was
    class Move
      def initialize(project, term:, from:, to:)
        @project = project
        @graph = project.graph
        @term = term
        @from = from.to_s.strip.empty? ? nil : from
        @to = to
      end

      def ops
        raise Error, "drop the term on another term" if resolved(@to).nil? || resolved(@to) == resolved(@term)
        raise Error, "#{@term} is there already" if @from && resolved(@from) == resolved(@to)
        concept?(@term) ? leave_concept + arrive_as_concept : leave_class + arrive_as_class
      end

      private

      def resolved(id)
        @project.resolve(id)
      end

      def type?(id, type)
        @graph.has_statement?(RDF::Statement(resolved(id), RDF.type, type))
      end

      def concept?(id)
        type?(id, SKOS.Concept)
      end

      def scheme?(id)
        type?(id, SKOS.ConceptScheme)
      end

      def thing?(id)
        resolved(id) == OWL.Thing
      end

      def op(action, target)
        { "action" => action, "subject" => @term, "target" => target }
      end

      # A top concept leaves its scheme only for another scheme; under a concept of the same scheme it stays in it.
      def leave_concept
        return [] unless @from
        return scheme?(@to) ? [op("remove_in_scheme", @from)] : [] if scheme?(@from)
        [op("remove_broader", @from)]
      end

      def arrive_as_concept
        [op(scheme?(@to) ? "add_top_concept" : "add_broader", @to)]
      end

      def leave_class
        @from && !thing?(@from) ? [op("remove_subclass_of", @from)] : []
      end

      def arrive_as_class
        thing?(@to) ? [] : [op("add_subclass_of", @to)]
      end
    end
  end
end
