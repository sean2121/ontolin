module Ontolin
  module Ops
    # What ties the model to the vocabulary: a class, property or individual points at the SKOS concept
    # that says what it means (:CustomerRecord dcterms:subject :Customer). The definition and the synonyms
    # stay with the concept, in one place.
    class ConceptLinks < Builder
      MEANING = RDF::URI("http://purl.org/dc/terms/subject")
      ACTIONS = %w[add_class_for_concept link_concept unlink_concept].freeze

      def build
        case action
        when "add_class_for_concept" then add_class_for_concept
        when "link_concept" then link
        when "unlink_concept" then unlink
        end
      end

      private

      def concept?(term)
        stated?(term, RDF.type, SKOS.Concept)
      end

      # A class that stands for a concept: it has the concept's labels, points at the concept,
      # and sits under the classes that stand for the concept's broader concepts.
      def add_class_for_concept
        concept = target
        fail!("#{name(concept)} is not a concept") unless concept?(concept)
        fail!("the class needs an id of its own: #{name(concept)} is the concept") if subject == concept
        Ops.refuse_existing(@project, @graph, subject)
        add(subject, RDF.type, OWL.Class)
        objects(concept, SKOS.prefLabel).each { |label| add(subject, RDFS.label, label) }
        add(subject, MEANING, concept)
        classes_above(concept).each { |parent| add(subject, RDFS.subClassOf, parent) }
      end

      # The classes that stand for the broader concepts of a concept.
      def classes_above(concept)
        broader = objects(concept, SKOS.broader) + @graph.query({ predicate: SKOS.narrower, object: concept }).map(&:subject)
        linked = broader.uniq.flat_map { |above| @graph.query({ predicate: MEANING, object: above }).map(&:subject) }
        linked.uniq.select { |term| stated?(term, RDF.type, OWL.Class) }
      end

      def link
        term, concept = term_and_concept
        caution("#{name(term)} is linked to #{name(concept)} already") if stated?(term, MEANING, concept)
        add(mention(term), MEANING, concept)
      end

      def unlink
        term, concept = term_and_concept
        found = stated(term, MEANING, concept)
        fail!("#{name(term)} is not linked to #{name(concept)}") if found.empty?
        remove(*found)
      end

      # The op names the two in either order: the concept is the one that is a skos:Concept.
      def term_and_concept
        both = [subject, target]
        concepts = both.select { |term| concept?(term) }
        fail!("neither #{name(subject)} nor #{name(target)} is a concept") if concepts.empty?
        fail!("both are concepts; relate two concepts with add_related or add_exact_match") if concepts.size == 2
        [(both - concepts).first, concepts.first]
      end
    end
  end
end
