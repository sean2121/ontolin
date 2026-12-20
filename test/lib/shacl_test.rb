require "test_helper"
require "tmpdir"

# SHACL: constraints on the data of a class, and what breaks them.
class ShaclTest < Minitest::Test
  ORDERS = <<~TTL.freeze
    @prefix : <http://ex.org/o#> .
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .

    :Customer a owl:Class .
    :Corporation a owl:Class ; rdfs:subClassOf :Customer .
    :Order a owl:Class .
    :name a owl:DatatypeProperty .
    :orderDate a owl:DatatypeProperty .
    :placedBy a owl:ObjectProperty .

    :acme a :Corporation ; :name "Acme" .
    :nameless a :Corporation .
    :order1 a :Order ; :orderDate "2026-12-01"^^xsd:date ; :placedBy :acme .
    :order2 a :Order ; :orderDate "yesterday" ; :placedBy :acme , :order1 .
  TTL

  def setup
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "o.ttl"), ORDERS)
    @p = Ontolin::Project.open(@dir, "o")
  end

  def teardown
    @p.flush
    FileUtils.rm_rf(@dir)
  end

  def op(action, **fields)
    { "action" => action }.merge(fields.transform_keys(&:to_s))
  end

  def apply(*ops)
    changes = Ontolin::Ops.apply(@p, ops)
    assert_empty changes.flat_map(&:warnings)
  end

  def messages
    Ontolin::ShaclCheck.new(@p).issues.map(&:message).sort
  end

  def constraints(id)
    Ontolin::View.new(@p).constraints(@p.resolve(id)).map { |c| [c[:p][:id], c[:cardinality], c.dig(:type, :id)] }
  end

  def test_without_shapes_nothing_is_checked
    assert_empty Ontolin::ShaclCheck.new(@p).issues
  end

  def test_constraints_are_set_and_checked_against_the_data
    apply(op("set_constraint", subject: "Customer", property: "name", text: "1..1", range: "xsd:string"),
          op("set_constraint", subject: "Order", property: "orderDate", text: "1..1", range: "xsd:date"),
          op("set_constraint", subject: "Order", property: "placedBy", text: "1..1", range: "Customer"))
    assert_equal [[":name", "1..1", "xsd:string"]], constraints("Customer")
    assert_equal [[":orderDate", "1..1", "xsd:date"], [":placedBy", "1..1", ":Customer"]], constraints("Order").sort
    # :nameless is a corporation, and so a customer; :acme is a customer for the same reason.
    assert_equal [":nameless :name: at least 1 needed, 0 given",
                  ':order2 :orderDate: "yesterday" is not a xsd:date',
                  ":order2 :placedBy: :order1 is not a :Customer",
                  ":order2 :placedBy: at most 1 allowed, 2 given"], messages
    issue = Ontolin::ShaclCheck.new(@p).issues_about(@p.resolve("nameless")).first
    assert_equal [:error, "sh:minCount"], [issue.level, issue.rule]
  end

  def test_a_constraint_is_replaced_and_removed
    apply(op("set_constraint", subject: "Customer", property: "name", text: "1..1"))
    apply(op("set_constraint", subject: "Customer", property: "name", text: "0..1", range: "xsd:string"))
    assert_equal [[":name", "0..1", "xsd:string"]], constraints("Customer")
    assert_empty messages
    apply(op("remove_constraint", subject: "Customer", property: "name"))
    assert_empty constraints("Customer")
    assert_empty @p.graph.query({ predicate: Ontolin::SH.path }).to_a
  end

  def test_a_constraint_that_says_nothing_is_refused
    changes, = Ontolin::Ops.plan(@p, [op("set_constraint", subject: "Customer", property: "name", text: "0..*"),
                                      op("set_constraint", subject: "Customer", property: "name", text: "many"),
                                      op("remove_constraint", subject: "Customer", property: "name")])
    assert_match(/say how many values/, changes[0].warnings.first)
    assert_match(/min\.\.max/, changes[1].warnings.first)
    assert_match(/has no constraint on :name/, changes[2].warnings.first)
  end

  # Shapes written by hand, in a file of their own, are checked the same way; so are concepts.
  def test_shapes_from_a_file_are_checked
    File.write(File.join(@dir, "o", "ontologies", "rules.ttl"), <<~TTL)
      @prefix : <http://ex.org/rules#> . @prefix o: <http://ex.org/o#> . @prefix sh: <http://www.w3.org/ns/shacl#> .
      :OrderRule a sh:NodeShape ; sh:targetClass o:Order ;
        sh:property [ sh:path o:placedBy ; sh:maxCount 1 ; sh:message "an order has one customer" ; sh:severity sh:Warning ] .
    TTL
    @p.refresh
    issue = Ontolin::ShaclCheck.new(@p).issues.first
    assert_equal [:warning, "sh:maxCount", ":order2: an order has one customer"], [issue.level, issue.rule, issue.message]
  end

  def test_constraints_survive_the_turtle_file
    apply(op("set_constraint", subject: "Order", property: "orderDate", text: "1..1", range: "xsd:date"))
    @p.flush
    text = File.read(File.join(@dir, "o", "ontologies", "o.ttl"))
    assert_match(/:OrderShape a sh:NodeShape/, text)
    assert_match(/sh:targetClass :Order/, text)
  end
end
