# Everything the entity page shows, derived from Ontolin::View#entity.
class EntityPage
  OUT_NAMES = {
    "rdf:type" => "Type", "rdfs:subClassOf" => "Parent classes", "skos:broader" => "Broader", "skos:related" => "Related",
    "skos:exactMatch" => "Exact match", "skos:closeMatch" => "Close match", "skos:inScheme" => "In scheme",
    "dcterms:subject" => "Concept"
  }.freeze
  IN_NAMES = {
    "rdf:type" => "Instances", "rdfs:range" => "Range of", "schema:rangeIncludes" => "Range of",
    "skos:related" => "Related", "skos:member" => "Member of", "skos:inScheme" => "Concepts in this scheme"
  }.freeze
  # Literal-valued properties listed under Annotations, in this order.
  ANNOTATION_PROPS = %w[rdfs:label skos:prefLabel skos:altLabel skos:definition rdfs:comment dcterms:description skos:scopeNote].freeze
  # Stated from either side, and listed once in a group of their own.
  TWO_SIDED = %w[owl:inverseOf skos:topConceptOf skos:hasTopConcept].freeze
  SHOWN_ELSEWHERE_OUT = (ANNOTATION_PROPS + TWO_SIDED + %w[skos:narrower owl:equivalentClass owl:disjointWith rdfs:subClassOf skos:broader]).freeze
  # "Disjoint with" and "Equivalent to" already list both directions.
  SHOWN_ELSEWHERE_IN = (TWO_SIDED + %w[rdfs:subClassOf skos:broader skos:narrower owl:disjointWith owl:equivalentClass]).freeze
  # The ops that take a relation back together with what the other side states. Any other value is
  # removed as the one statement it is.
  REMOVE_ACTIONS = { "skos:related" => "remove_related", "skos:inScheme" => "remove_in_scheme", "dcterms:subject" => "unlink_concept" }.freeze
  # What the "Add" dialog of a description offers: [name, action], by kind of term.
  CLASS_ADDITIONS = [["SubClass of", "add_subclass_of"], ["Equivalent to", "add_equivalent_class"], ["Disjoint with", "add_disjoint_with"]].freeze
  CONCEPT_ADDITIONS = [["Broader", "add_broader"], ["Related", "add_related"], ["In scheme", "add_in_scheme"], ["Top concept of", "add_top_concept"],
                       ["Exact match", "add_exact_match"], ["Close match", "add_close_match"],
                       ["Meaning of (class or property)", "link_concept"]].freeze
  CARDINALITIES = [["exactly 1 (1..1)", "1..1"], ["at most 1 (0..1)", "0..1"], ["at least 1 (1..*)", "1..*"], ["any number (0..*)", "0..*"]].freeze
  PROPERTY_KINDS = %w[object_property datatype_property property].freeze
  # What the statements of a concept point at: other concepts and schemes, or (Meaning of) a class or property.
  LINKED_FROM_CONCEPT = (%w[concept scheme class] + PROPERTY_KINDS).freeze
  NEW_PROPERTIES = [["Object property (to another class)", "add_object_property"], ["Data property (a value)", "add_datatype_property"]].freeze
  BUILTIN_TYPES = %w[owl:Class rdfs:Class skos:Concept owl:ObjectProperty owl:DatatypeProperty owl:NamedIndividual].freeze
  BUILTIN_TEXT = {
    "owl:Thing" => "The class of all individuals. Every class is a subclass of owl:Thing.",
    "owl:topObjectProperty" => "The object property that relates every pair of individuals. Every object property is a subproperty of it.",
    "owl:topDataProperty" => "The data property that relates every individual to every literal. Every data property is a subproperty of it."
  }.freeze

  EXPRESSION_NOTE = "Manchester syntax: hasTopping some CheeseTopping · hasTopping only (A or B) · Pizza and (hasTopping min 2 CheeseTopping) · " \
                    "not A · hasOrigin value Italy. Terms are written by id.".freeze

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

  def scheme?
    kinds.include?("scheme")
  end

  def property?
    kinds.any? { |k| k.end_with?("property") }
  end

  # Only object properties have inverses.
  def object_property?
    kinds.include?("object_property")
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
    return top_concepts if scheme? && !concept?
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

  # The properties stated as inverses of this one, by either of the two.
  def inverse_of
    (nodes_out("owl:inverseOf") + nodes_in("owl:inverseOf")).uniq { |n| n[:id] }
  end

  # The schemes this concept is a top concept of, whichever side states it.
  def top_concept_of
    (nodes_out("skos:topConceptOf") + nodes_in("skos:hasTopConcept")).uniq { |n| n[:id] }
  end

  # The top concepts of this scheme, whichever side states it.
  def top_concepts
    (nodes_out("skos:hasTopConcept") + nodes_in("skos:topConceptOf")).uniq { |n| n[:id] }
  end

  # What the toolbar button for a new term under this one says; nil when there is no such button.
  def child_name
    return "Subclass" if class?
    return "Narrower concept" if concept?
    return "Top concept" if scheme?
    return nil unless new_property_action
    builtin? ? "Property" : "Subproperty"
  end

  # The dialogs that make a new term from this one, each { title:, hidden:, fields: }; nil when the term has none.

  # A new term under this one: a subclass, a narrower concept, a top concept of a scheme, a subproperty.
  def child_dialog
    return nil unless child_name
    if new_property_action
      title = builtin? ? "New #{kind_name(kinds.first)}" : "New subproperty of #{label}"
      fields = new_term_fields("lowerCamelCase") + [{ name: "op[domain]", label: "Domain (class)", complete: %w[class] }, range_field]
      return { title: title, hidden: { "op[action]" => new_property_action, "op[target]" => id }, fields: fields }
    end
    action = class? ? "add_class" : "add_concept"
    { title: "New #{child_name.downcase} of #{label}", hidden: { "op[action]" => action, "op[target]" => id },
      fields: class? ? new_term_fields("UpperCamelCase") : numbered_term_fields }
  end

  # A new property of this class: the class is its domain.
  def property_dialog
    return nil unless class? && !thing?
    fields = [{ name: "op[action]", label: "Kind", options: NEW_PROPERTIES }] + new_term_fields("lowerCamelCase") + [range_field]
    { title: "New property of #{label}", hidden: { "op[domain]" => id }, fields: fields }
  end

  # A new individual of this class.
  def individual_dialog
    return nil unless class? && !thing?
    { title: "New individual of #{label}", hidden: { "op[action]" => "add_individual", "op[target]" => id }, fields: new_term_fields("UpperCamelCase") }
  end

  # What the data of this class must look like (SHACL): how many values a property has, and what they are.
  def constraint_dialog
    return nil unless class? && !thing?
    { title: "Constraint on the data of #{label}", hidden: { "op[subject]" => id, "op[action]" => "set_constraint" },
      fields: [{ name: "op[property]", label: "Property (id)", placeholder: "orderDate", required: true, complete: PROPERTY_KINDS },
               { name: "op[text]", label: "How many values", options: CARDINALITIES },
               { name: "op[range]", label: "Values are (datatype such as xsd:date, or a class)", complete: %w[class] }],
      note: "Checked against the individuals of #{label} and of its subclasses; what breaks it is listed under Check. " \
            "A constraint on the same property is replaced." }
  end

  # The properties whose domain is this class or a class above it: [{ id:, label:, range:, from: }],
  # from being the class it is inherited from.
  def properties
    class? && !thing? ? e[:props] || [] : []
  end

  # The constraints the SHACL shapes of this class state: [{ p:, cardinality:, type: }].
  def constraints
    e[:constraints] || []
  end

  # A class that stands for this concept in the model: it gets the concept's labels and points back at it.
  def class_dialog
    return nil unless concept?
    { title: "New class for #{label}", hidden: { "op[action]" => "add_class_for_concept", "op[target]" => id },
      fields: [{ name: "op[subject]", label: "Class id (its own, not the concept's)", placeholder: "UpperCamelCase", required: true }],
      note: "The class gets the labels of the concept and points at it; the definition stays with the concept. " \
            "It is placed under the classes of the broader concepts, when they have one." }
  end

  # The classes, properties and individuals that point at this concept as what they mean.
  def meaning_of
    nodes_in("dcterms:subject")
  end

  # The "Add" dialog of the description: its title, hidden fields, fields and note. Nil for terms that have none.
  def description_dialog
    subject = { "op[subject]" => id }
    if class? && !thing?
      { title: "Add to the description of #{label}", hidden: subject, note: EXPRESSION_NOTE,
        fields: [{ name: "op[action]", label: "Statement", options: CLASS_ADDITIONS },
                 { name: "op[text]", label: "Class or class expression", placeholder: "hasTopping some CheeseTopping", required: true }] }
    elsif concept?
      { title: "Add to the description of #{label}", hidden: subject,
        fields: [{ name: "op[action]", label: "Statement", options: CONCEPT_ADDITIONS },
                 { name: "op[target]", label: "Concept, scheme, class or property (id or IRI)", required: true, complete: LINKED_FROM_CONCEPT }] }
    elsif scheme?
      { title: "Add a top concept to #{label}", hidden: { "op[action]" => "add_top_concept", "op[target]" => id },
        fields: [{ name: "op[subject]", label: "Concept (id)", required: true, complete: %w[concept] }] }
    elsif object_property?
      { title: "Add an inverse of #{label}", hidden: subject.merge("op[action]" => "add_inverse_of"),
        fields: [{ name: "op[target]", label: "Property (id)", placeholder: "isToppingOf", required: true, complete: %w[object_property] }] }
    end
  end

  # Expressions that Ontolin can show but not read back (datatype facets) have no edit and remove buttons.
  def editable_expression?(tokens)
    tokens.none? { |token| token[:text].to_s.include?("unsupported") }
  end

  # The op that takes one value of a relation back; nil for a value that cannot be named (a blank node).
  def removal(property, value)
    if value.key?(:literal)
      { action: "remove_property_value", subject: id, property: property, text: value[:literal], lang: value[:lang] }
    elsif REMOVE_ACTIONS.key?(property)
      { action: REMOVE_ACTIONS[property], subject: id, target: value[:id] }
    elsif node?(value)
      { action: "remove_property_value", subject: id, property: property, target: value[:id] }
    end
  end

  def axioms
    e[:axioms] || { equivalent_to: [], subclass_of: [], disjoint_with: [] }
  end

  def description_empty?
    axioms.values.all?(&:empty?) && relations.empty? && incoming.empty? && referenced_by.empty? && !builtin? &&
      inverse_of.empty? && top_concepts.empty? && top_concept_of.empty? && meaning_of.empty? && constraints.empty? &&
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
      SHOWN_ELSEWHERE_IN.include?(r[:p]) || (concept? && r[:p] == "dcterms:subject") || domain?(r[:p]) || !node?(r[:s]) || (r[:p] == "skos:related" && related.include?(r[:s][:id]))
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

  # The op that makes a property like this one; nil for terms that are not object or data properties.
  def new_property_action
    return "add_object_property" if object_property?
    "add_datatype_property" if kinds.include?("datatype_property")
  end

  # The fields of a new concept: the id may be left empty, and is then a number.
  def numbered_term_fields
    fields = new_term_fields(Outline::NUMBERED_HINT)
    fields.first[:required] = false
    fields
  end

  def new_term_fields(placeholder)
    [{ name: "op[subject]", label: "Id", placeholder: placeholder, required: true },
     { name: "op[text]", label: "Label" },
     { name: "op[lang]", label: "Language", value: lang, short: true }]
  end

  def range_field
    { name: "op[range]", label: "Range (class, or datatype such as xsd:date)", placeholder: "xsd:string", complete: %w[class] }
  end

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
