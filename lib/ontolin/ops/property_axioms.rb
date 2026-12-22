module Ontolin
  module Ops
    # owl:inverseOf between two object properties (hasTopping / isToppingOf). Stated once, it holds in both directions.
    class PropertyAxioms < Builder
      ACTIONS = %w[add_inverse_of remove_inverse_of].freeze

      def build
        mention_subject
        action == "add_inverse_of" ? add_inverse : remove_inverse
      end

      private

      def add_inverse
        if stated?(subject, OWL.inverseOf, target) || stated?(target, OWL.inverseOf, subject)
          caution("#{name(subject)} and #{name(target)} are inverses already")
        end
        add(subject, OWL.inverseOf, mention(target))
      end

      def remove_inverse
        found = stated(subject, OWL.inverseOf, target) + stated(target, OWL.inverseOf, subject)
        fail!("#{name(subject)} is not stated as the inverse of #{name(target)}") if found.empty?
        remove(*found)
      end
    end
  end
end
