# The sidebar trees of one project: one tree per tab (the same split as Protégé's entity tabs),
# with descendant counts and an index for loading one level at a time.
class Outline
  TABS = [
    { key: "classes", label: "Classes", name: "classes", kind: "class", dot: "class", rooted: true },
    { key: "object_properties", label: "Object", name: "object properties", kind: "object_property", dot: "property", rooted: true },
    { key: "data_properties", label: "Data", name: "data properties", kind: "datatype_property", dot: "property", rooted: true },
    { key: "annotation_properties", label: "Annot.", name: "annotation properties", kind: "annotation_property", dot: "property" },
    { key: "individuals", label: "Individuals", name: "individuals", kind: "individual", dot: "individual" },
    { key: "concepts", label: "Concepts", name: "concepts", kind: "concept", dot: "concept" }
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

  # Number of entities in a tab; built-in ones (owl:Thing, rdfs:label ...) are listed but not counted.
  def count(key)
    nodes = roots(key)
    return nodes.first&.dig(:n).to_i if Outline.tab(key.to_s)[:rooted]
    nodes.sum { |n| (BUILTIN.include?(n[:iri]) ? 0 : 1) + n[:n] }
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
