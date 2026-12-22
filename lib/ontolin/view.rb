module Ontolin
  # Read-side helpers: trees, entity details, and a compact listing for the LLM.
  class View
    LABEL_PROPS = [SKOS.prefLabel, RDFS.label].freeze
    # schema.org states domains/ranges with its own (non-RDFS) properties.
    DOMAIN_PROPS = [RDFS.domain, RDF::URI("https://schema.org/domainIncludes"), RDF::URI("http://schema.org/domainIncludes")].freeze
    RANGE_PROPS = [RDFS.range, RDF::URI("https://schema.org/rangeIncludes"), RDF::URI("http://schema.org/rangeIncludes")].freeze

    KIND_TYPES = {
      "class" => [OWL.Class, RDFS.Class],
      "concept" => [SKOS.Concept],
      "scheme" => [SKOS.ConceptScheme],
      # Characteristics that only object properties can have imply "object property".
      "object_property" => [OWL.ObjectProperty, OWL.TransitiveProperty, OWL.SymmetricProperty, OWL.InverseFunctionalProperty,
                            RDF::URI("#{OWL}AsymmetricProperty"), RDF::URI("#{OWL}ReflexiveProperty"), RDF::URI("#{OWL}IrreflexiveProperty")],
      "datatype_property" => [OWL.DatatypeProperty],
      "annotation_property" => [OWL.AnnotationProperty],
      "property" => [RDF.Property],
      "individual" => [OWL.NamedIndividual]
    }.freeze

    # Built-in roots of the Protégé hierarchies, keyed by the kind of tree they head.
    TOPS = {
      "class" => OWL.Thing,
      "object_property" => RDF::URI("http://www.w3.org/2002/07/owl#topObjectProperty"),
      "datatype_property" => RDF::URI("http://www.w3.org/2002/07/owl#topDataProperty")
    }.freeze

    # Annotation properties every OWL ontology has. Protégé lists them whether or not the file declares them.
    BUILTIN_ANNOTATIONS = [RDFS.label, RDFS.comment, RDFS.seeAlso, RDFS.isDefinedBy,
                           *%w[versionInfo deprecated priorVersion backwardCompatibleWith incompatibleWith].map { |n| RDF::URI("#{OWL}#{n}") }].freeze

    # render: "name" shows prefixed names (archi:LibraryViewpoint), as in Protégé;
    #         "label" shows the value of an annotation property in the preferred language.
    # label_props: the annotation properties to take that value from, tried from first to last.
    # scope: one ontology of the project; trees and search then list its terms only.
    def initialize(project, lang: nil, render: "name", label_props: nil, scope: nil)
      @p = project
      @g = project.graph # every ontology of the project
      @scope = scope
      @lang = lang
      @render = render == "label" ? "label" : "name"
      @label_props = label_props.presence || LABEL_PROPS
    end

    # Annotation properties offered for showing terms by: the usual label properties, the ones in use, then the ontology's own.
    def label_candidates
      (LABEL_PROPS + @label_props + subjects_of("annotation_property")).uniq.map { |u| @p.compact(u) }
    end

    def kinds(uri)
      types = @g.query({ subject: uri, predicate: RDF.type }).map(&:object)
      k = KIND_TYPES.select { |_, ts| (ts & types).any? }.keys
      k.delete("property") if k.any? { |x| x.end_with?("_property") }
      k << "class" if k.empty? && (@g.has_statement?(RDF::Statement(nil, RDFS.subClassOf, uri)) || @g.query({ subject: uri, predicate: RDFS.subClassOf }).any?)
      k << "individual" if k.empty? && types.any? { |t| class?(t) }
      k = ["annotation_property", "builtin"] if BUILTIN_ANNOTATIONS.include?(uri)
      k
    end

    # All labels, one index per label property, built once per view (a tree of thousands of nodes needs one label each).
    def labels
      @labels ||= @label_props.map do |pr|
        @g.query({ predicate: pr }).each_with_object({}) do |st, idx|
          (idx[st.subject] ||= []) << st.object if st.object.literal? && !st.object.to_s.strip.empty?
        end
      end
    end

    # The first label property that has a usable value wins. Within a property: the reader's language,
    # then a value without a language tag (the author's own language), then English.
    # Labels in other languages (e.g. pizza's Portuguese ones) are not used for display.
    def preferred_label(uri)
      labels.each do |idx|
        values = idx[uri] or next
        pick = values.find { |l| @lang && l.language.to_s == @lang } ||
               values.find { |l| l.language.nil? || l.language.to_s.empty? } ||
               values.find { |l| l.language.to_s == "en" }
        return pick.to_s if pick
      end
      nil
    end

    def label(uri)
      preferred_label(uri) || local_name(uri)
    end

    def local_name(uri)
      uri.to_s.split(/[#\/]/).last.to_s
    end

    # Terms from other namespaces are shown with their declared prefix (eo:EnterpriseObject);
    # without a declared prefix, by name only (ADMetaModel), as in Protégé.
    def node(uri)
      n = { iri: uri.to_s, id: @p.compact(uri), label: display(uri) }
      o = @p.owner_of(uri)
      return n if o.nil? || o.equal?(@p.main)
      o.readonly? ? n.merge(from: o.location, readonly: true) : n.merge(from: o.location)
    end

    # In the namespace of one of the project's ontologies.
    def member?(uri)
      @p.local?(uri)
    end

    def in_scope?(uri)
      @scope.nil? || @p.owner_of(uri).equal?(@scope)
    end

    def display(uri)
      id = @p.compact(uri)
      return (@render == "name" ? local_name(uri) : label(uri)) if id.start_with?("<") # no declared prefix (ADMetaModel)
      return id if !member?(uri)               # other namespaces keep their prefix (eo:EnterpriseObject)
      name = id.start_with?(":") ? id[1..] : id # the default (":") prefix is not shown
      return name unless @render == "label"
      preferred_label(uri) || name             # no label in a preferred language: the prefixed name
    end

    # External classes (from owl:imports such as iso42010:ADMetaModel) are shown only as
    # superclasses of this project's classes, together with their own stated ancestors.
    # External classes that nothing here extends (snomed:... in schema.org) stay out of the tree.
    # Named superclasses as Protégé's asserted hierarchy shows them: rdfs:subClassOf named classes,
    # plus the named conjuncts of an intersection the class is equivalent to (or a subclass of).
    # E.g. CheeseyPizza ≡ Pizza and (hasTopping some CheeseTopping) sits under Pizza.
    def class_parents
      @class_parents ||= begin
        map = Hash.new { |h, k| h[k] = [] }
        @g.query({ predicate: RDFS.subClassOf }).each do |st|
          st.object.uri? ? map[st.subject] << st.object : map[st.subject].concat(named_conjuncts(st.object))
        end
        @g.query({ predicate: OWL.equivalentClass }).each do |st|
          map[st.subject].concat(named_conjuncts(st.object)) if st.subject.uri? && st.object.node?
          map[st.object].concat(named_conjuncts(st.subject)) if st.object.uri? && st.subject.node?
        end
        map.each_value(&:uniq!)
        map
      end
    end

    def named_conjuncts(expr)
      head = @g.query({ subject: expr, predicate: OWL.intersectionOf }).first&.object
      items = []
      while head && head != RDF.nil && items.size < 1000
        first = @g.query({ subject: head, predicate: RDF.first }).first&.object
        items << first if first&.uri?
        head = @g.query({ subject: head, predicate: RDF.rest }).first&.object
      end
      items
    end

    def external_ancestors(local_classes)
      found = Set.new
      queue = local_classes.dup
      while (c = queue.shift)
        class_parents.fetch(c, []).each do |pa|
          next unless !member?(pa) && pa != OWL.Thing && !found.include?(pa)
          found << pa
          queue << pa
        end
      end
      found.to_a
    end

    def subjects_of(kind)
      types = KIND_TYPES.fetch(kind)
      set = types.flat_map { |t| @g.query({ predicate: RDF.type, object: t }).map(&:subject) }
      if kind == "class"
        # Classes with a stated parent, and parents that are only referenced (not declared).
        set.concat(class_parents.keys.select(&:uri?))
        set.concat(class_parents.values.flatten)
        local = set.select { |u| member?(u) && in_scope?(u) }
        set = local | external_ancestors(local)
      end
      if kind == "object_property"
        # Plain rdf:Property (schema.org and other RDFS vocabularies) is listed with object properties.
        typed = Set.new(%w[datatype_property annotation_property].flat_map { |k| KIND_TYPES[k] }.flat_map { |t| @g.query({ predicate: RDF.type, object: t }).map(&:subject) })
        set.concat(@g.query({ predicate: RDF.type, object: RDF.Property }).map(&:subject).reject { |u| typed.include?(u) })
      end
      set = set.select { |u| in_scope?(u) } if @scope && kind != "class"
      set.concat(BUILTIN_ANNOTATIONS) if kind == "annotation_property"
      if kind == "concept"
        [SKOS.broader, SKOS.narrower].each do |pr|
          @g.query({ predicate: pr }).each { |st| set << st.subject << st.object }
        end
      end
      if kind == "individual"
        @g.query({ predicate: RDF.type }).each { |st| set << st.subject if class?(st.object) && !st.object.to_s.start_with?(OWL.to_s) }
      end
      set.select(&:uri?).uniq
    end

    def class?(uri)
      @g.has_statement?(RDF::Statement(uri, RDF.type, OWL.Class)) ||
        @g.has_statement?(RDF::Statement(uri, RDF.type, RDFS.Class))
    end

    # Returns nested { iri, id, label, children } for classes (subClassOf) or concepts (broader/narrower).
    def tree(kind)
      members = subjects_of(kind).to_set
      parents = Hash.new { |h, k| h[k] = [] }
      if kind == "class"
        class_parents.each { |c, ps| parents[c].concat(ps) }
      elsif kind.end_with?("property")
        @g.query({ predicate: RDFS.subPropertyOf }).each { |st| parents[st.subject] << st.object if st.object.uri? }
      else
        @g.query({ predicate: SKOS.broader }).each { |st| parents[st.subject] << st.object }
        @g.query({ predicate: SKOS.narrower }).each { |st| parents[st.object] << st.subject }
      end
      children = Hash.new { |h, k| h[k] = [] }
      parents.each { |c, ps| ps.uniq.each { |pa| children[pa] << c if members.include?(pa) } }
      roots = members.reject { |m| parents[m].any? { |pa| members.include?(pa) } }
      build = lambda do |uri, seen|
        n = node(uri)
        kids = seen.include?(uri) ? [] : children[uri].uniq.map { |c| build.call(c, seen + [uri]) }
        n.merge(children: kids.sort_by { |k| k[:label].downcase })
      end
      nodes = roots.map { |r| build.call(r, []) }.sort_by { |n| n[:label].downcase }
      nodes = under_schemes(nodes) { |concept| build.call(concept, []) } if kind == "concept"
      TOPS[kind] ? [top_root(kind, nodes)] : nodes
    end

    # The concept tree starts at the concept schemes: each lists its top concepts, with their narrower
    # concepts below. Concepts that are in no scheme stay at the top, after the schemes.
    # roots: the nodes of the concepts that have no broader concept; the block builds the node of any other concept.
    def under_schemes(roots)
      schemes = subjects_of("scheme")
      return roots if schemes.empty?
      root_nodes = roots.to_h { |n| [n[:iri], n] }
      listed = Set.new
      scheme_nodes = schemes.map do |scheme|
        tops = top_concepts(scheme, root_nodes)
        listed.merge(tops.map(&:to_s))
        children = tops.map { |concept| root_nodes[concept.to_s] || yield(concept) }
        node(scheme).merge(scheme: true, children: children.sort_by { |n| n[:label].downcase })
      end
      scheme_nodes.sort_by { |n| n[:label].downcase } + roots.reject { |n| listed.include?(n[:iri]) }
    end

    # The concepts listed directly under a scheme: its stated top concepts, and the concepts of the scheme
    # that have no broader concept (many vocabularies state skos:inScheme only).
    def top_concepts(scheme, root_nodes)
      stated = @g.query({ subject: scheme, predicate: SKOS.hasTopConcept }).map(&:object) +
               @g.query({ predicate: SKOS.topConceptOf, object: scheme }).map(&:subject)
      members = @g.query({ predicate: SKOS.inScheme, object: scheme }).map(&:subject)
      unparented = members.select { |concept| root_nodes.key?(concept.to_s) }
      (stated + unparented).select(&:uri?).uniq
    end

    # The scheme a concept without broader concepts is listed under in the tree, if any.
    def scheme_above(concept)
      schemes = @g.query({ subject: concept, predicate: SKOS.topConceptOf }).map(&:object) +
                @g.query({ predicate: SKOS.hasTopConcept, object: concept }).map(&:subject) +
                @g.query({ subject: concept, predicate: SKOS.inScheme }).map(&:object)
      schemes.find { |scheme| scheme.uri? && @g.has_statement?(RDF::Statement(scheme, RDF.type, SKOS.ConceptScheme)) }
    end

    # Like Protégé, class and property trees hang under owl:Thing / owl:topObjectProperty /
    # owl:topDataProperty, whether or not the file states it.
    def top_root(kind, nodes)
      top = TOPS[kind].to_s
      stated = nodes.find { |n| n[:iri] == top }
      others = nodes.reject { |n| n.equal?(stated) }
      kids = ((stated ? stated[:children] : []) + others).uniq { |n| n[:iri] }.sort_by { |n| n[:label].downcase }
      top_node(TOPS[kind]).merge(children: kids)
    end

    def top_node(uri)
      id = "owl:#{uri.to_s.split('#').last}"
      { iri: uri.to_s, id: id, label: id }
    end

    def thing_node
      top_node(OWL.Thing)
    end

    def flat(kind)
      subjects_of(kind).map { |u| node(u) }.sort_by { |n| n[:label].downcase }
    end

    def term_json(term)
      if term.literal?
        { literal: term.to_s, lang: term.language&.to_s, datatype: term.language ? nil : term.datatype&.then { |d| @p.compact(d) } }
      elsif term.uri?
        node(term)
      else
        { blank: term.to_s }
      end
    end

    def entity(uri)
      out = @g.query({ subject: uri }).map { |st| { p: @p.compact(st.predicate), o: term_json(st.object) } }
      inc = @g.query({ object: uri }).map { |st| { p: @p.compact(st.predicate), s: term_json(st.subject) } }
      if (kind = TOPS.key(uri))
        subs = tree(kind).first[:children].map { |n| n.reject { |key, _| key == :children } }
        return top_node(uri).merge(kinds: [kind, "builtin"], out: out, in: inc, path: [], props: [], subclasses: subs)
      end
      k = kinds(uri)
      chain = path(uri)
      top_kind = k.find { |x| TOPS.key?(x) }
      chain.unshift(top_node(TOPS[top_kind])) if top_kind && chain.first&.dig(:iri) != TOPS[top_kind].to_s
      subs = k.include?("class") ? class_parents.select { |_, ps| ps.include?(uri) }.keys.map { |c| node(c) }.sort_by { |n| n[:label].downcase } : nil
      parents = k.include?("class") ? class_parents.fetch(uri, []).map { |c| node(c) } : nil
      node(uri).merge(kinds: k, out: out, in: inc, path: chain, props: class_props(uri), axioms: axioms(uri), parents: parents, subclasses: subs,
                      links: links_of(uri), constraints: constraints(uri))
    end

    # What the SHACL shapes of a class ask of its members: { p: the property, cardinality: "1..1", type: datatype or class }.
    def constraints(uri)
      Shapes.new(@g).constraints_of(uri).map do |constraint|
        { p: node(constraint.path), cardinality: constraint.cardinality, type: constraint.type && node(constraint.type) }
      end
    end

    # Predicates that say how terms are arranged or typed rather than how two terms relate.
    NOT_LINKS = [RDF.type, RDFS.subClassOf, RDFS.subPropertyOf, *DOMAIN_PROPS, *RANGE_PROPS, OWL.equivalentClass, OWL.disjointWith,
                 OWL.inverseOf, OWL.equivalentProperty, SKOS.broader, SKOS.narrower, SKOS.inScheme, SKOS.topConceptOf,
                 SKOS.hasTopConcept, RDFS.isDefinedBy, RDFS.seeAlso].freeze

    # Links a graph can draw between named terms, beyond the hierarchy:
    #   Margherita --hasTopping--> TomatoTopping   from "hasTopping some TomatoTopping" in a class description
    #   Order --placedBy--> Customer               from a property's domain and range
    # Computed once per graph: { out: { subject => [[property, object]] }, in: { object => [[property, subject]] } }.
    def links
      @p.memo(:links) do
        found = []
        [RDFS.subClassOf, OWL.equivalentClass].each do |pred|
          @g.query({ predicate: pred }).each do |st|
            restriction_links(st.object) { |prop, filler| found << [st.subject, prop, filler] } if st.subject.uri? && st.object.node?
          end
        end
        DOMAIN_PROPS.flat_map { |d| @g.query({ predicate: d }).map(&:subject) }.uniq.each do |prop|
          domains = DOMAIN_PROPS.flat_map { |d| @g.query({ subject: prop, predicate: d }).map(&:object) }.select(&:uri?)
          ranges = RANGE_PROPS.flat_map { |r| @g.query({ subject: prop, predicate: r }).map(&:object) }.select(&:uri?)
          ranges.reject! { |r| r.to_s.start_with?(RDF::XSD.to_s) || r == RDFS.Literal }
          domains.product(ranges) { |d, r| found << [d, prop, r] } if prop.uri?
        end
        found.uniq!
        { out: found.group_by(&:first).transform_values { |rows| rows.map { |_, p, o| [p, o] } },
          in: found.group_by(&:last).transform_values { |rows| rows.map { |s, p, _| [p, s] } } }
      end
    end

    # Yields [property, named filler] for each restriction at the top level of a class expression.
    def restriction_links(expr, seen = Set.new, &block)
      return unless expr.node? && seen.add?(expr)
      one = ->(pred) { @g.query({ subject: expr, predicate: pred }).first&.object }
      if (prop = one.call(OWL.onProperty))
        filler = [OWL.someValuesFrom, OWL.allValuesFrom, OWL.hasValue, OWL.onClass].filter_map { |q| one.call(q) }.first
        named_members(filler).each { |o| yield prop, o } if prop.uri? && filler
      else
        [OWL.intersectionOf, OWL.unionOf].each { |q| (head = one.call(q)) && list_items(head).each { |it| restriction_links(it, seen, &block) } }
      end
    end

    # The named classes a filler stands for: itself, or the members of "A or B" / "A and B".
    def named_members(term, depth = 0)
      return [term] if term.uri?
      return [] unless term.node? && depth < 5
      [OWL.unionOf, OWL.intersectionOf].flat_map do |q|
        head = @g.query({ subject: term, predicate: q }).first&.object
        head ? list_items(head).flat_map { |it| named_members(it, depth + 1) } : []
      end
    end

    def list_items(head)
      items = []
      while head && head != RDF.nil && items.size < 1000
        first = @g.query({ subject: head, predicate: RDF.first }).first&.object
        items << first if first
        head = @g.query({ subject: head, predicate: RDF.rest }).first&.object
      end
      items
    end

    # The links of one term, including plain statements between two terms of this ontology (skos:related, hasCountryOfOrigin).
    def links_of(uri)
      out = links[:out].fetch(uri, []).dup
      inc = links[:in].fetch(uri, []).dup
      linked = ->(pred, other) { other.uri? && other != uri && !NOT_LINKS.include?(pred) && !@g.query({ subject: other }).first.nil? }
      @g.query({ subject: uri }).each { |st| out << [st.predicate, st.object] if linked.call(st.predicate, st.object) }
      @g.query({ object: uri }).each { |st| inc << [st.predicate, st.subject] if linked.call(st.predicate, st.subject) }
      # A property and its inverse say one thing (Pizza hasBase PizzaBase, PizzaBase isBaseOf Pizza): keep the link that starts at this term.
      inc.reject! { |q, t| out.any? { |pr, o| o == t && inverses[pr]&.include?(q) } }
      rows = ->(pairs) { pairs.uniq.map { |p, t| { p: node(p), node: node(t) } }.sort_by { |r| [r[:p][:label].downcase, r[:node][:label].downcase] } }
      out = rows.call(out)
      { out: out, in: rows.call(inc) - out } # a link stated in both directions (skos:related) is drawn once
    end

    # { class => the other members of each owl:AllDisjointClasses group it is in }.
    # Protégé writes three or more mutually disjoint classes this way instead of pairwise owl:disjointWith.
    def disjoint_groups
      @p.memo(:disjoint_groups) do
        @g.query({ predicate: RDF.type, object: RDF::URI("#{OWL}AllDisjointClasses") }).each_with_object({}) do |st, h|
          head = @g.query({ subject: st.subject, predicate: RDF::URI("#{OWL}members") }).first&.object
          members = head ? list_items(head) : []
          members.each { |c| (h[c] ||= []).concat(members - [c]) }
        end
      end
    end

    # { property => its inverses }, in both directions whichever side states owl:inverseOf.
    def inverses
      @p.memo(:inverses) do
        @g.query({ predicate: OWL.inverseOf }).each_with_object({}) do |st, h|
          (h[st.subject] ||= Set.new) << st.object
          (h[st.object] ||= Set.new) << st.subject
        end
      end
    end

    # Protégé-style class description: every asserted superclass / equivalent / disjoint,
    # including anonymous class expressions, rendered in Manchester syntax.
    def axioms(uri)
      m = Manchester.new(@g, method(:node))
      equivalent = @g.query({ subject: uri, predicate: OWL.equivalentClass }).map(&:object) +
                   @g.query({ predicate: OWL.equivalentClass, object: uri }).map(&:subject).select(&:uri?)
      disjoint = @g.query({ subject: uri, predicate: OWL.disjointWith }).map(&:object) +
                 @g.query({ predicate: OWL.disjointWith, object: uri }).map(&:subject) +
                 disjoint_groups.fetch(uri, [])
      {
        equivalent_to: equivalent.uniq.map { |t| m.render(t) },
        subclass_of: @g.query({ subject: uri, predicate: RDFS.subClassOf }).map { |st| m.render(st.object) },
        disjoint_with: disjoint.uniq.map { |t| m.render(t) }
      }
    end

    def parents_of(uri)
      (class_parents.fetch(uri, []) +
        @g.query({ subject: uri, predicate: RDFS.subPropertyOf }).map(&:object) +
        @g.query({ subject: uri, predicate: SKOS.broader }).map(&:object) +
        @g.query({ predicate: SKOS.narrower, object: uri }).map(&:subject)).select(&:uri?).uniq
    end

    # First-parent chain from the root down to the direct parent (for breadcrumbs).
    def path(uri)
      chain = []
      cur = uri
      while (pa = parents_of(cur).first) && !chain.include?(pa) && pa != uri
        chain.unshift(pa)
        cur = pa
      end
      scheme = scheme_above(chain.first || uri)
      chain.unshift(scheme) if scheme
      chain.map { |u| node(u) }
    end

    # Properties whose domain is this class or one of its ancestors.
    def class_props(uri)
      seen = []
      queue = [uri]
      rows = []
      while (c = queue.shift)
        next if seen.include?(c)
        seen << c
        DOMAIN_PROPS.flat_map { |dp| @g.query({ predicate: dp, object: c }).to_a }.each do |st|
          range = RANGE_PROPS.lazy.map { |rp| @g.query({ subject: st.subject, predicate: rp }).first&.object }.find(&:itself)
          kind = if @g.has_statement?(RDF::Statement(st.subject, RDF.type, OWL.DatatypeProperty)) then "datatype"
                 elsif @g.has_statement?(RDF::Statement(st.subject, RDF.type, OWL.ObjectProperty)) then "object"
                 end
          rows << node(st.subject).merge(kind: kind, range: range && node(range), from: c == uri ? nil : node(c))
        end
        queue.concat(class_parents.fetch(c, []))
      end
      rows
    end

    def search(q)
      hits = @g.search(q.to_s).select { |s| in_scope?(s) }.first(50)
      hits.map { |s| node(s).merge(kinds: kinds(s)) }
    end

    # A class expression (a blank node) is listed in Manchester syntax, as the ops take it.
    def listing_object(term)
      return term.inspect_literal if term.literal?
      return @p.compact(term) if term.uri?
      @manchester ||= Manchester.new(@g, ->(uri) { { id: @p.compact(uri) } })
      Manchester.text(@manchester.render(term))
    end

    def listing
      by_subject = @g.statements.select { |st| st.subject.uri? }.group_by(&:subject)
      by_subject.keys.sort_by(&:to_s).map do |s|
        parts = [@p.compact(s), "(#{kinds(s).join(',').then { |k| k.empty? ? 'other' : k }})"]
        by_subject[s].each do |st|
          next if st.predicate == RDF.type && KIND_TYPES.values.flatten.include?(st.object)
          parts << "#{@p.compact(st.predicate)} #{listing_object(st.object)}"
        end
        parts.join(" | ")
      end.join("\n")
    end
  end
end

class RDF::Literal
  def inspect_literal
    language ? "#{to_s.inspect}@#{language}" : to_s.inspect
  end
end
