require "set"

module Ontolin
  # Checks the SKOS vocabulary of a project.
  #
  # Errors are the integrity conditions of the SKOS Reference (https://www.w3.org/TR/skos-reference/):
  # data that breaks them is not consistent SKOS. Warnings are habits most vocabularies keep
  # (a preferred label for every concept, a scheme for every concept, no cycles).
  #
  # Each check is one method that returns its issues; CHECKS lists them in the order they are reported.
  class SkosCheck
    CHECKS = %i[
      several_preferred_labels
      label_used_twice
      related_to_broader
      conflicting_mappings
      concept_and_scheme
      broader_cycles
      missing_preferred_label
      shared_preferred_label
      top_concept_with_broader
      scheme_without_top_concept
      concept_without_scheme
      undefined_references
    ].freeze

    # What each rule is about, for the heading of its issues.
    TITLES = {
      "S14" => "More than one preferred label in a language",
      "S13" => "One label used as preferred, alternative or hidden at once",
      "S27" => "Related concepts that are also broader and narrower",
      "S46" => "Exact match that is also a broad, narrow or related match",
      "S9" => "A concept that is also a scheme or a collection",
      "cycle" => "Concepts that are broader than themselves",
      "no-label" => "Concepts without a preferred label",
      "same-label" => "Concepts of one scheme that share a preferred label",
      "top-broader" => "Top concepts that have a broader concept",
      "no-top" => "Schemes without a top concept",
      "no-scheme" => "Concepts in no scheme",
      "undefined" => "References to terms that are not described"
    }.freeze

    LABELS = { "skos:prefLabel" => SKOS.prefLabel, "skos:altLabel" => SKOS.altLabel, "skos:hiddenLabel" => SKOS.hiddenLabel }.freeze
    HIERARCHY_MATCHES = { "skos:broadMatch" => SKOS.broadMatch, "skos:narrowMatch" => SKOS.narrowMatch, "skos:relatedMatch" => SKOS.relatedMatch }.freeze
    REFERENCES = [SKOS.broader, SKOS.narrower, SKOS.related, SKOS.inScheme, SKOS.topConceptOf, SKOS.hasTopConcept].freeze

    def initialize(project)
      @project = project
      @graph = project.graph
    end

    # Every issue of the project, errors first. Computed once for a state of the ontologies.
    def issues
      @project.memo(:skos_issues) do
        found = CHECKS.flat_map { |check| send(check) }
        found.sort_by { |issue| issue.level == :error ? 0 : 1 }
      end
    end

    def issues_about(term)
      issues.select { |issue| issue.terms.include?(term) }
    end

    private

    def error(rule, terms, message)
      Issue.new(level: :error, rule: rule, title: TITLES.fetch(rule), terms: terms, message: message)
    end

    def warning(rule, terms, message)
      Issue.new(level: :warning, rule: rule, title: TITLES.fetch(rule), terms: terms, message: message)
    end

    def name(term)
      term.uri? ? @project.compact(term) : term.to_s
    end

    def statements(predicate)
      @graph.query({ predicate: predicate })
    end

    def typed(type)
      @graph.query({ predicate: RDF.type, object: type }).map(&:subject).select(&:uri?)
    end

    def concepts
      @concepts ||= typed(SKOS.Concept)
    end

    def schemes
      @schemes ||= typed(SKOS.ConceptScheme)
    end

    # { concept => its preferred labels }
    def preferred_labels
      @preferred_labels ||= statements(SKOS.prefLabel).select { |st| st.object.literal? }.group_by(&:subject).transform_values { |sts| sts.map(&:object) }
    end

    # { concept => the concepts stated as broader, by skos:broader or by the other side's skos:narrower }
    def broader
      @broader ||= begin
        map = Hash.new { |hash, concept| hash[concept] = [] }
        statements(SKOS.broader).each { |st| map[st.subject] << st.object }
        statements(SKOS.narrower).each { |st| map[st.object] << st.subject }
        map.each_value(&:uniq!)
        map
      end
    end

    # Every concept above a concept, however many steps up.
    def ancestors(concept)
      @ancestors ||= {}
      @ancestors[concept] ||= begin
        found = Set.new
        queue = broader.fetch(concept, []).dup
        while (above = queue.shift)
          queue.concat(broader.fetch(above, [])) if found.add?(above)
        end
        found
      end
    end

    # { concept => the schemes it is in }
    def schemes_of
      @schemes_of ||= begin
        map = Hash.new { |hash, concept| hash[concept] = [] }
        statements(SKOS.inScheme).each { |st| map[st.subject] << st.object }
        statements(SKOS.topConceptOf).each { |st| map[st.subject] << st.object }
        statements(SKOS.hasTopConcept).each { |st| map[st.object] << st.subject }
        map.each_value(&:uniq!)
        map
      end
    end

    # [concept, scheme] for every top concept, whichever side states it.
    def top_concepts
      @top_concepts ||= (statements(SKOS.topConceptOf).map { |st| [st.subject, st.object] } +
                         statements(SKOS.hasTopConcept).map { |st| [st.object, st.subject] }).uniq
    end

    # Almost every term that is described has a type: those are looked up at once, the others one by one.
    def described?(term)
      @with_type ||= statements(RDF.type).map(&:subject).to_set
      @with_type.include?(term) || @graph.has_subject?(term)
    end

    # --- errors: SKOS integrity conditions ---

    # S14: a resource has no more than one value of skos:prefLabel per language tag.
    def several_preferred_labels
      preferred_labels.flat_map do |concept, labels|
        labels.group_by { |label| label.language.to_s }.select { |_, same| same.size > 1 }.map do |language, same|
          tag = language.empty? ? "without a language" : "in #{language}"
          error("S14", [concept], "#{name(concept)} has #{same.size} preferred labels #{tag}: #{same.map(&:to_s).join(', ')}")
        end
      end
    end

    # S13: skos:prefLabel, skos:altLabel and skos:hiddenLabel are pairwise disjoint.
    def label_used_twice
      uses = Hash.new { |hash, key| hash[key] = [] }
      LABELS.each do |property, predicate|
        statements(predicate).each { |st| uses[[st.subject, st.object]] << property if st.object.literal? }
      end
      uses.select { |_, properties| properties.uniq.size > 1 }.map do |(concept, label), properties|
        error("S13", [concept], "#{name(concept)} has #{label.inspect_literal} as #{properties.uniq.join(' and ')}")
      end
    end

    # S27: skos:related is disjoint with skos:broaderTransitive.
    def related_to_broader
      pairs = statements(SKOS.related).select { |st| ancestors(st.subject).include?(st.object) || ancestors(st.object).include?(st.subject) }
      pairs.map { |st| [st.subject, st.object].sort_by(&:to_s) }.uniq.map do |one, other|
        error("S27", [one, other], "#{name(one)} and #{name(other)} are related, but one is broader than the other")
      end
    end

    # S46: skos:exactMatch is disjoint with skos:broadMatch (and so skos:narrowMatch) and skos:relatedMatch.
    def conflicting_mappings
      exact = statements(SKOS.exactMatch).flat_map { |st| [[st.subject, st.object], [st.object, st.subject]] }.to_set
      HIERARCHY_MATCHES.flat_map do |property, predicate|
        statements(predicate).select { |st| exact.include?([st.subject, st.object]) }.map do |st|
          error("S46", [st.subject, st.object].select(&:uri?), "#{name(st.subject)} is both skos:exactMatch and #{property} of #{name(st.object)}")
        end
      end
    end

    # S9 and S37: a concept is not a concept scheme, and not a collection.
    def concept_and_scheme
      others = { "a concept scheme" => schemes, "a collection" => typed(SKOS.Collection) }
      typed_as_both = others.flat_map do |what, terms|
        (concepts & terms).map { |term| error("S9", [term], "#{name(term)} is both a concept and #{what}") }
      end
      typed_as_both + schemes_used_as_concepts
    end

    # Broader, narrower and related hold between concepts, so a scheme named by one of them is taken for a concept.
    def schemes_used_as_concepts
      [SKOS.broader, SKOS.narrower, SKOS.related].flat_map do |predicate|
        statements(predicate).select { |statement| schemes.include?(statement.object) }.map do |statement|
          error("S9", [statement.subject, statement.object],
                "#{name(statement.subject)} names #{name(statement.object)} as a #{predicate.to_s[/\w+\z/]} concept, but it is a concept scheme")
        end
      end
    end

    # --- warnings ---

    def broader_cycles
      broader.keys.select { |concept| concept.uri? && ancestors(concept).include?(concept) }.map do |concept|
        warning("cycle", [concept], "#{name(concept)} is broader than itself: its broader concepts lead back to it")
      end
    end

    def missing_preferred_label
      (concepts - preferred_labels.keys).map do |concept|
        warning("no-label", [concept], "#{name(concept)} has no preferred label")
      end
    end

    # Two concepts of one scheme under the same preferred label cannot be told apart by their readers.
    def shared_preferred_label
      users = Hash.new { |hash, key| hash[key] = [] }
      preferred_labels.slice(*concepts).each do |concept, labels|
        in_schemes = schemes_of.fetch(concept, [nil])
        labels.product(in_schemes) { |label, scheme| users[[scheme, label.to_s.downcase, label.language.to_s]] << [concept, label] }
      end
      shared = users.values.select { |uses| uses.map(&:first).uniq.size > 1 }
      shared.map { |uses| [uses.map(&:first).uniq.sort_by(&:to_s), uses.first.last] }.uniq.map do |terms, label|
        warning("same-label", terms, "#{terms.map { |term| name(term) }.join(', ')} share the preferred label #{label.inspect_literal}")
      end
    end

    def top_concept_with_broader
      top_concepts.filter_map do |concept, scheme|
        inside = broader.fetch(concept, []).select { |above| schemes_of.fetch(above, []).include?(scheme) }
        next if inside.empty?
        warning("top-broader", [concept, scheme], "#{name(concept)} is a top concept of #{name(scheme)}, but has a broader concept there: #{name(inside.first)}")
      end
    end

    def scheme_without_top_concept
      with_top = top_concepts.map(&:last)
      (schemes - with_top).map do |scheme|
        warning("no-top", [scheme], "#{name(scheme)} has no top concept")
      end
    end

    # Only when the project uses schemes at all.
    def concept_without_scheme
      return [] if schemes.empty?
      (concepts - schemes_of.keys).map do |concept|
        warning("no-scheme", [concept], "#{name(concept)} is in no concept scheme")
      end
    end

    # A term of this project that is pointed at, but that nothing describes: usually a typo or a deleted concept.
    def undefined_references
      REFERENCES.flat_map do |predicate|
        missing = statements(predicate).select { |st| st.object.uri? && @project.local?(st.object) && !described?(st.object) }
        missing.map do |st|
          warning("undefined", [st.subject, st.object].select(&:uri?), "#{name(st.subject)} points at #{name(st.object)} (#{name(predicate)}), which is not described")
        end
      end
    end
  end
end
