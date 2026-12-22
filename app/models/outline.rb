# The sidebar trees of one project: one tree per tab (the same split as Protégé's entity tabs),
# with descendant counts and an index for loading one level at a time.
class Outline
  # What the Id field of a new concept or scheme says: it may be left empty (see Ontolin::Ops::NUMBERED).
  NUMBERED_HINT = "Empty: numbered".freeze

  # add, child: the op that makes a new term under a row of the tree, and what that term is called.
  TABS = [
    { key: "classes", label: "Classes", name: "classes", kind: "class", dot: "class", rooted: true,
      add: "add_class", child: "subclass" },
    { key: "object_properties", label: "Object", name: "object properties", kind: "object_property", dot: "property", rooted: true },
    { key: "data_properties", label: "Data", name: "data properties", kind: "datatype_property", dot: "property", rooted: true },
    { key: "annotation_properties", label: "Annot.", name: "annotation properties", kind: "annotation_property", dot: "property" },
    { key: "individuals", label: "Individuals", name: "individuals", kind: "individual", dot: "individual" },
    { key: "concepts", label: "Concepts", name: "concepts", kind: "concept", dot: "concept",
      add: "add_concept", child: "narrower concept" }
  ].freeze

  BUILTIN = Ontolin::View::BUILTIN_ANNOTATIONS.to_set(&:to_s).freeze

  def self.tab(key)
    TABS.find { |t| t[:key] == key }
  end

  # The tab an entity of these kinds is listed in.
  def self.tab_for(kinds)
    return "concepts" if (kinds & %w[concept scheme]).any?
    return "object_properties" if kinds.include?("property")
    TABS.find { |t| kinds.include?(t[:kind]) }&.dig(:key) || "classes"
  end

  attr_reader :trees

  def initialize(view)
    @trees = TABS.to_h { |t| [t[:key].to_sym, t[:key] == "individuals" ? view.flat("individual") : view.tree(t[:kind])] }
    @index = @trees.transform_values { |nodes| {}.tap { |index| annotate(nodes, index) } }
  end

  def roots(key)
    @trees.fetch(key.to_sym)
  end

  def children(key, id)
    @index.fetch(key.to_sym)[id]&.dig(:children) || []
  end

  # Number of entities in a tab. Built-in ones (owl:Thing, rdfs:label ...) and the concept schemes
  # that head the concept tree are listed but not counted.
  def count(key)
    nodes = roots(key)
    return nodes.first&.dig(:n).to_i if Outline.tab(key.to_s)[:rooted]
    nodes.sum do |n|
      own = BUILTIN.include?(n[:iri]) || n[:scheme] ? 0 : 1
      own + n[:n]
    end
  end

  # The concept schemes, and the concepts that are at the top of the tree because they are in no scheme.
  def schemes
    roots(:concepts).select { |n| n[:scheme] }
  end

  def concepts_outside_schemes
    roots(:concepts).reject { |n| n[:scheme] }
  end

  private

  # Stores the number of descendants on every node (:n) and indexes nodes by id.
  def annotate(nodes, index)
    nodes.sum do |n|
      n[:n] = annotate(n[:children] || [], index)
      index[n[:id]] ||= n
      1 + n[:n]
    end
  end
end
