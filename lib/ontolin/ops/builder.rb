module Ontolin
  module Ops
    # What the builders of the newer ops share: reading the op's fields, and collecting the statements
    # to add and to remove in the change. A builder handles the actions listed in its ACTIONS.
    class Builder
      def self.handles?(action)
        self::ACTIONS.include?(action)
      end

      def initialize(project, graph, op, change)
        @project = project
        @graph = graph
        @op = op
        @change = change
      end

      private

      def action
        @op["action"]
      end

      def fail!(message)
        raise Error, "#{action}: #{message}"
      end

      # The term a field names; the op is refused without it.
      def term(field)
        @project.resolve(@op[field]) or fail!("#{field} is required")
      end

      def subject
        @subject ||= term("subject")
      end

      def target
        @target ||= term("target")
      end

      def name(term)
        term.uri? ? @project.compact(term) : term.to_s
      end

      def add(subject, predicate, object)
        @change.add << RDF::Statement(subject, predicate, object)
      end

      def remove(*statements)
        @change.remove.concat(statements)
      end

      def caution(message)
        @change.warnings << message
      end

      def stated?(subject, predicate, object)
        @graph.has_statement?(RDF::Statement(subject, predicate, object))
      end

      # The statements with this subject, predicate and object that the graph has.
      def stated(subject, predicate, object)
        @graph.query({ subject: subject, predicate: predicate, object: object }).to_a
      end

      def objects(subject, predicate)
        @graph.query({ subject: subject, predicate: predicate }).map(&:object)
      end

      # Warns about a term of this project that nothing describes yet (usually a typo).
      def mention(term)
        return term unless term.uri? && @project.local?(term) && !@graph.has_subject?(term)
        caution("#{name(term)} is not defined yet")
        term
      end

      def mention_subject
        mention(subject)
      end
    end
  end
end
