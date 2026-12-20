module Ontolin
  module Ops
    # SKOS concept schemes: the schemes themselves, which concepts are in them, and their top concepts.
    class Taxonomy < Builder
      ACTIONS = %w[add_concept add_scheme add_broader add_related add_in_scheme remove_in_scheme add_top_concept remove_top_concept remove_related].freeze

      def build
        case action
        when "add_concept" then add_concept
        when "add_scheme" then add_scheme
        when "add_broader" then add_broader
        when "add_related" then add_related
        when "add_in_scheme" then add_in_scheme
        when "remove_in_scheme" then remove_in_scheme
        when "add_top_concept" then add_top_concept
        when "remove_top_concept" then remove_top_concept
        when "remove_related" then remove_related
        end
      end

      private

      def scheme?(term)
        stated?(term, RDF.type, SKOS.ConceptScheme)
      end

      def create(type)
        Ops.refuse_existing(@project, @graph, subject)
        add(subject, RDF.type, type)
        text = @op["text"]
        add(subject, SKOS.prefLabel, RDF::Literal.new(text, language: @op["lang"])) if text
      end

      # The target is the broader concept, or a scheme the new concept is a top concept of.
      # Under a broader concept, the new one is in the schemes of that concept.
      def add_concept
        create(SKOS.Concept)
        return unless @op["target"]
        return link_top_concept(subject, target) if scheme?(target)
        add(subject, SKOS.broader, mention(target))
        objects(target, SKOS.inScheme).each { |scheme| add(subject, SKOS.inScheme, scheme) }
      end

      def add_scheme
        create(SKOS.ConceptScheme)
      end

      # A top concept that is put under another concept has moved down: it stops being a top concept
      # of the schemes that concept is in, and stays in them.
      def add_broader
        mention_subject
        refuse_scheme(target, "to put #{name(subject)} at the top of it, make it a top concept of the scheme")
        add(subject, SKOS.broader, mention(target))
        schemes_of(target).each { |scheme| remove(*top_concept_statements(subject, scheme)) }
      end

      def add_related
        mention_subject
        refuse_scheme(target, "to put #{name(subject)} in it, add it to the scheme")
        add(subject, SKOS.related, mention(target))
      end

      # Broader and related concepts are concepts: a scheme is not one of the terms it holds.
      def refuse_scheme(term, instead)
        fail!("#{name(term)} is a concept scheme, not a concept; #{instead}") if scheme?(term)
      end

      def schemes_of(concept)
        named_by_scheme = @graph.query({ predicate: SKOS.hasTopConcept, object: concept }).map(&:subject)
        (objects(concept, SKOS.inScheme) + objects(concept, SKOS.topConceptOf) + named_by_scheme).uniq
      end

      def add_in_scheme
        mention_subject
        caution("#{name(subject)} is in #{name(target)} already") if stated?(subject, SKOS.inScheme, target)
        warn_unless_scheme(target)
        add(subject, SKOS.inScheme, mention(target))
      end

      # A concept that leaves a scheme is not its top concept any more.
      def remove_in_scheme
        found = stated(subject, SKOS.inScheme, target) + top_concept_statements(subject, target)
        fail!("#{name(subject)} is not in #{name(target)}") if found.empty?
        remove(*found)
      end

      def add_top_concept
        mention_subject
        caution("#{name(subject)} is a top concept of #{name(target)} already") if top_concept_statements(subject, target).any?
        caution("#{name(subject)} has a broader concept; a top concept usually has none") if objects(subject, SKOS.broader).any?
        warn_unless_scheme(target)
        link_top_concept(subject, mention(target))
      end

      def remove_top_concept
        found = top_concept_statements(subject, target)
        fail!("#{name(subject)} is not a top concept of #{name(target)}") if found.empty?
        remove(*found)
      end

      def remove_related
        found = stated(subject, SKOS.related, target) + stated(target, SKOS.related, subject)
        fail!("#{name(subject)} is not related to #{name(target)}") if found.empty?
        remove(*found)
      end

      # Both directions are written, as most vocabularies do; a top concept is also in the scheme.
      def link_top_concept(concept, scheme)
        add(concept, SKOS.topConceptOf, scheme)
        add(scheme, SKOS.hasTopConcept, concept)
        add(concept, SKOS.inScheme, scheme)
      end

      def top_concept_statements(concept, scheme)
        stated(concept, SKOS.topConceptOf, scheme) + stated(scheme, SKOS.hasTopConcept, concept)
      end

      def warn_unless_scheme(term)
        caution("#{name(term)} is not a concept scheme") if @graph.has_subject?(term) && !scheme?(term)
      end
    end
  end
end
