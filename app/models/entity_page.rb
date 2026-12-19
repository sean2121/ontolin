# Everything the entity page shows, derived from Ontolin::View#entity.
class EntityPage
  OUT_NAMES = {
    "rdf:type" => "Type", "rdfs:subClassOf" => "Parent classes", "skos:broader" => "Broader", "skos:related" => "Related",
    "skos:exactMatch" => "Exact match", "skos:closeMatch" => "Close match", "skos:inScheme" => "In scheme"
  }.freeze
  IN_NAMES = {
    "rdf:type" => "Instances", "rdfs:range" => "Range of", "schema:rangeIncludes" => "Range of",
    "skos:related" => "Related", "skos:member" => "Member of"
  }.freeze
  # Literal-valued properties listed under Annotations, in this order.
  ANNOTATION_PROPS = %w[rdfs:label skos:prefLabel skos:altLabel skos:definition rdfs:comment dcterms:description skos:scopeNote].freeze
  SHOWN_ELSEWHERE_OUT = (ANNOTATION_PROPS + %w[skos:narrower owl:equivalentClass owl:disjointWith rdfs:subClassOf skos:broader]).freeze
  # "Disjoint with" and "Equivalent to" already list both directions.
  SHOWN_ELSEWHERE_IN = %w[rdfs:subClassOf skos:broader skos:narrower owl:disjointWith owl:equivalentClass].freeze
  BUILTIN_TYPES = %w[owl:Class rdfs:Class skos:Concept owl:ObjectProperty owl:DatatypeProperty owl:NamedIndividual].freeze
  BUILTIN_TEXT = {
    "owl:Thing" => "The class of all individuals. Every class is a subclass of owl:Thing.",
    "owl:topObjectProperty" => "The object property that relates every pair of individuals. Every object property is a subproperty of it.",
    "owl:topDataProperty" => "The data property that relates every individual to every literal. Every data property is a subproperty of it."
  }.freeze

  # Lists up to this length start open; longer ones start closed.
  OPEN_UP_TO = 10

  attr_reader :e, :lang

  # full_graph: the graph draws every neighbor (opened from its "+N more" box).
  def initialize(entity, lang, full_graph: false)
    @e = entity
    @lang = lang
    @full_graph = full_graph
  end

  def id
    e[:id]
  end

  # The file of the term's ontology, when it is not the project's main one ("vendor/eo.ttl").
  def from
    e[:from]
  end

  # Terms of vendor/ ontologies stay as they were borrowed.
  def vendored?
    e[:readonly].present?
  end

  def readonly?
    builtin? || vendored?
  end

  def label
    e[:label]
  end

  def iri
    e[:iri]
  end

  def kinds
    e[:kinds]
  end

  def path
    e[:path]
  end

  def tab
    Outline.tab_for(kinds)
  end

  def class?
    kinds.include?("class")
  end

  def concept?
    kinds.include?("concept")
  end

  def property?
    kinds.any? { |k| k.end_with?("property") }
  end

  def builtin?
    kinds.include?("builtin")
  end

  def thing?
    builtin? && id == "owl:Thing"
  end

  def kind_name(kind)
    { "property" => "rdf property", "builtin" => "built-in" }[kind] || kind.tr("_", " ")
  end

  def builtin_text
    BUILTIN_TEXT[id] || (kinds.include?("annotation_property") ? "Built-in annotation property. Every ontology has it, whether or not the file declares it." : "Built-in OWL entity.")
  end

  # Labels, definitions and comments: [property, name, literals], like any other group of values.
  def annotations
    rows = e[:out].select { |r| ANNOTATION_PROPS.include?(r[:p]) && r[:o].key?(:literal) }
    rows.group_by { |r| r[:p] }.sort_by { |p, _| ANNOTATION_PROPS.index(p) }.map { |p, rs| [p, p, rs.map { |r| r[:o] }] }
  end

  def parents
    stated = class? ? (e[:parents] || nodes_out("rdfs:subClassOf")) : nodes_out("skos:broader")
    # Top-level classes sit under owl:Thing (the breadcrumb path starts there).
    stated.any? || !class? || thing? ? stated : path.last(1)
  end

  def children
    return e[:subclasses] || [] if builtin?
    return e[:subclasses] || nodes_in("rdfs:subClassOf") if class?
    nodes_in("skos:broader") + nodes_out("skos:narrower")
  end

  def individual?
    kinds.include?("individual")
  end

  # The classes an individual belongs to.
  def types
    nodes_out("rdf:type").reject { |n| BUILTIN_TYPES.include?(n[:id]) || n[:id] == "owl:Thing" }
  end

  # The terms around this one, laid out for drawing. Nil when there is nothing to draw.
  def graph
    return if builtin? || property?
    above = individual? && !class? && !concept? ? types : parents
    links = e[:links] || { out: [], in: [] }
    return if above.empty? && children.empty? && links[:out].empty? && links[:in].empty?
    NeighborGraph.new(label, above: above, below: children, out: links[:out], incoming: links[:in], instance: above.equal?(types) || (individual? && !class? && !concept?), full: @full_graph)
  end

  def domain
    nodes_where { |p| domain?(p) }
  end

  def range
    nodes_where { |p| range?(p) }
  end

  def axioms
    e[:axioms] || { equivalent_to: [], subclass_of: [], disjoint_with: [] }
  end

  def description_empty?
    axioms.values.all?(&:empty?) && relations.empty? && incoming.empty? && referenced_by.empty? && !builtin? &&
      !(concept? && (parents.any? || children.any?))
  end

  # Named superclasses first, then class expressions.
  def subclass_of
    axioms[:subclass_of].sort_by { |tokens| tokens.size == 1 && tokens[0].key?(:id) ? 0 : 1 }
  end

  def relations
    rows = e[:out].reject do |r|
      SHOWN_ELSEWHERE_OUT.include?(r[:p]) || domain?(r[:p]) || range?(r[:p]) ||
        (r[:p] == "rdf:type" && node?(r[:o]) && BUILTIN_TYPES.include?(r[:o][:id]))
    end
    rows.group_by { |r| r[:p] }.map { |p, rs| [p, OUT_NAMES[p] || p, rs.map { |r| r[:o] }] }
  end

  # Blank nodes here are internal OWL structure (owl:unionOf lists, restrictions): not useful as links.
  def incoming
    # skos:related is usually stated in both directions: do not list the same term twice.
    related = nodes_out("skos:related").map { |n| n[:id] }
    rows = e[:in].reject do |r|
      SHOWN_ELSEWHERE_IN.include?(r[:p]) || domain?(r[:p]) || !node?(r[:s]) || (r[:p] == "skos:related" && related.include?(r[:s][:id]))
    end
    rows.group_by { |r| r[:p] }.map { |p, rs| [p, IN_NAMES[p] || p, rs.map { |r| r[:s] }] }
  end

  # Terms that point here through a property, as the graph draws on its left ("hasSpiciness some Mild" in a class description,
  # or a property's domain and range): [property, terms]. The graph cuts a long list short; this one is whole.
  def referenced_by
    shown = incoming.flat_map { |prop, _, terms| terms.map { |t| [prop, t[:id]] } }.to_set
    rows = (e.dig(:links, :in) || []).reject { |r| shown.include?([r[:p][:id], r[:node][:id]]) }
    rows.group_by { |r| r[:p][:id] }.map { |prop, rs| [prop, rs.map { |r| r[:node] }] }
  end

  private

  def node?(term)
    term.key?(:id)
  end

  def domain?(p)
    p == "rdfs:domain" || p.end_with?(":domainIncludes")
  end

  def range?(p)
    p == "rdfs:range" || p.end_with?(":rangeIncludes")
  end

  def nodes_out(p)
    e[:out].select { |r| r[:p] == p && node?(r[:o]) }.map { |r| r[:o] }
  end

  def nodes_in(p)
    e[:in].select { |r| r[:p] == p && node?(r[:s]) }.map { |r| r[:s] }
  end

  def nodes_where
    e[:out].select { |r| yield(r[:p]) && node?(r[:o]) }.map { |r| r[:o] }
  end
end
