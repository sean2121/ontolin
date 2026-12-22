require "test_helper"
require "tmpdir"

# A query someone writes: read-only, over the ontologies of one project.
class SparqlTest < Minitest::Test
  SHOP = <<~TTL.freeze
    @prefix : <http://ex.org/shop#> .
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .

    :Customer a owl:Class ; rdfs:label "customer"@en .
    :Order a owl:Class .
    :Corporation a owl:Class ; rdfs:subClassOf [ a owl:Restriction ; owl:onProperty :name ; owl:someValuesFrom rdfs:Literal ] .
  TTL

  OTHER = <<~TTL.freeze
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    <http://ex.org/other#Secret> a owl:Class .
  TTL

  def setup
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "shop.ttl"), SHOP)
    File.write(File.join(@dir, "other.ttl"), OTHER)
    @p = Ontolin::Project.open(@dir, "shop")
    Ontolin::Project.open(@dir, "other")
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def test_select_reads_only_this_project_with_its_prefixes
    answer = @p.sparql("SELECT ?c WHERE { ?c a owl:Class FILTER(isIRI(?c)) } ORDER BY ?c")
    assert_equal ["c"], answer.vars
    assert_equal %w[Corporation Customer Order].map { |n| RDF::URI("http://ex.org/shop##{n}") }, answer.rows.map(&:first)
  end

  def test_each_file_is_a_named_graph
    answer = @p.sparql("SELECT DISTINCT ?g WHERE { GRAPH ?g { :Customer a owl:Class } }")
    assert_equal 1, answer.rows.size
    assert answer.rows.first.first.to_s.start_with?("urn:ontolin:g:shop/")
  end

  def test_unbound_values_are_nil_and_literals_keep_their_language
    answer = @p.sparql("SELECT ?c ?label WHERE { ?c a owl:Class OPTIONAL { ?c rdfs:label ?label } } ORDER BY ?c")
    labels = answer.rows.to_h { |c, label| [c.to_s, label] }
    assert_equal RDF::Literal.new("customer", language: :en), labels["http://ex.org/shop#Customer"]
    assert_nil labels["http://ex.org/shop#Order"]
  end

  def test_blank_nodes_come_back_as_blank_nodes
    answer = @p.sparql("SELECT ?r WHERE { :Corporation rdfs:subClassOf ?r }")
    assert answer.rows.first.first.node?
  end

  def test_ask_and_construct
    assert_equal true, @p.sparql("ASK { :Order a owl:Class }").boolean
    assert_equal false, @p.sparql("ASK { <http://ex.org/other#Secret> a owl:Class }").boolean
    answer = @p.sparql("CONSTRUCT { ?c a owl:Class } WHERE { ?c rdfs:label ?l }")
    assert_equal %w[subject predicate object], answer.vars
    assert_equal [[RDF::URI("http://ex.org/shop#Customer"), RDF.type, RDF::OWL.Class]], answer.rows
  end

  def test_other_datasets_and_updates_are_refused
    assert_raises(Ontolin::Error) { @p.sparql("SELECT * FROM <http://ex.org/x> WHERE { ?s ?p ?o }") }
    assert_raises(Ontolin::Error) { @p.sparql("SELECT * WHERE { SERVICE <http://ex.org/sparql> { ?s ?p ?o } }") }
    assert_raises(Ontolin::Error) { @p.sparql("INSERT DATA { :x a :Order }") }
    assert_raises(Ontolin::Error) { @p.sparql("SELEC ?s") }
    refute @p.sparql("ASK { :x a :Order }").boolean
  end
end
