require "test_helper"
require "tmpdir"

# Editing a class description: restrictions and other class expressions, equivalent and disjoint classes, inverse properties.
class ClassAxiomsTest < Minitest::Test
  PIZZA = <<~TTL.freeze
    @prefix : <http://ex.org/p#> .
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .

    :Pizza a owl:Class .
    :Topping a owl:Class .
    :CheeseTopping a owl:Class ; rdfs:subClassOf :Topping .
    :TomatoTopping a owl:Class ; rdfs:subClassOf :Topping .
    :MeatTopping a owl:Class ; rdfs:subClassOf :Topping .
    :Italy a owl:NamedIndividual .
    :hasTopping a owl:ObjectProperty .
    :isToppingOf a owl:ObjectProperty .
    :hasOrigin a owl:ObjectProperty .
    :hasSize a owl:DatatypeProperty .
    :Margherita a owl:Class ; rdfs:subClassOf :Pizza ,
      [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:someValuesFrom :TomatoTopping ] .
    [] a owl:AllDisjointClasses ; owl:members ( :CheeseTopping :TomatoTopping :MeatTopping ) .
  TTL

  def setup
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "pz.ttl"), PIZZA)
    @p = Ontolin::Project.open(@dir, "pz")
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
    changes
  end

  # The class description as text: { subclass_of: [...], equivalent_to: [...], disjoint_with: [...] }
  def described(id)
    axioms = Ontolin::View.new(@p).axioms(@p.resolve(id))
    axioms.transform_values { |expressions| expressions.map { |tokens| Ontolin::Manchester.text(tokens) }.sort }
  end

  def test_expressions_are_read_and_written_back_unchanged
    expressions = [
      ":hasTopping some :CheeseTopping",
      ":hasTopping only (:CheeseTopping or :TomatoTopping)",
      ":Pizza and (:hasTopping min 2 :CheeseTopping) and (not (:hasTopping some :MeatTopping))",
      ":hasTopping exactly 1",
      ":hasOrigin value :Italy",
      ":hasSize value \"large\"@en",
      ":hasSize max 1 xsd:string",
      "inverse :isToppingOf some :Topping",
      ":hasOrigin some ({:Italy})",
      ":hasTopping Self"
    ]
    apply(*expressions.map { |text| op("add_subclass_of", subject: "Pizza", text: text) })
    assert_equal expressions.sort, described("Pizza")[:subclass_of]
  end

  def test_a_restriction_is_added_replaced_and_removed
    apply(op("add_subclass_of", subject: "Margherita", text: "hasTopping some CheeseTopping"))
    assert_equal [":Pizza", ":hasTopping some :CheeseTopping", ":hasTopping some :TomatoTopping"], described("Margherita")[:subclass_of]

    apply(op("replace_class_expression", subject: "Margherita", property: "rdfs:subClassOf",
             old_text: ":hasTopping some :CheeseTopping", text: "hasTopping only (CheeseTopping or TomatoTopping)"))
    assert_equal [":Pizza", ":hasTopping only (:CheeseTopping or :TomatoTopping)", ":hasTopping some :TomatoTopping"], described("Margherita")[:subclass_of]

    apply(op("remove_subclass_of", subject: "Margherita", text: ":hasTopping only (:CheeseTopping or :TomatoTopping)"),
          op("remove_subclass_of", subject: "Margherita", text: ":hasTopping some :TomatoTopping"))
    assert_equal [":Pizza"], described("Margherita")[:subclass_of]
    # Nothing of the removed expressions is left behind.
    assert_empty @p.graph.query({ predicate: Ontolin::OWL.onProperty }).to_a
  end

  def test_an_expression_survives_the_turtle_file
    apply(op("add_equivalent_class", subject: "Margherita", text: "Pizza and (hasTopping some CheeseTopping)"))
    @p.flush
    FileUtils.cp(File.join(@dir, "pz", "ontologies", "pz.ttl"), File.join(@dir, "copy.ttl"))
    copy = Ontolin::Project.open(@dir, "copy")
    axioms = Ontolin::View.new(copy).axioms(copy.resolve("Margherita"))
    assert_equal [":Pizza and (:hasTopping some :CheeseTopping)"], axioms[:equivalent_to].map { |tokens| Ontolin::Manchester.text(tokens) }
  end

  def test_a_cardinality_is_written_as_owl_types_it
    apply(op("add_subclass_of", subject: "Pizza", text: "hasTopping min 2 Topping"))
    @p.flush
    assert_match(/owl:minQualifiedCardinality "2"\^\^<?[^ ]*nonNegativeInteger>?/, File.read(File.join(@dir, "pz", "ontologies", "pz.ttl")))
  end

  def test_a_wrong_expression_is_refused_with_a_reason
    changes, = Ontolin::Ops.plan(@p, [op("add_subclass_of", subject: "Pizza", text: "hasTopping some"),
                                      op("add_subclass_of", subject: "Pizza", text: "hasTopping some (CheeseTopping"),
                                      op("add_subclass_of", subject: "Pizza", text: "hasTopping min many CheeseTopping"),
                                      op("remove_subclass_of", subject: "Pizza", text: "hasTopping some CheeseTopping")])
    assert changes.all? { |change| change.add.empty? && change.remove.empty? }
    assert_match(/expected a class or a property but found the end/, changes[0].warnings.first)
    assert_match(/expected "\)"/, changes[1].warnings.first)
    assert_match(/expected a number after min/, changes[2].warnings.first)
    assert_match(/does not state this/, changes[3].warnings.first)
  end

  def test_an_unknown_class_in_an_expression_is_pointed_out
    changes, = Ontolin::Ops.plan(@p, [op("add_subclass_of", subject: "Pizza", text: "hasTopping some ChesseTopping")])
    assert_equal [":ChesseTopping is not defined yet"], changes[0].warnings
  end

  def test_equivalent_classes_are_added_and_removed_from_either_side
    apply(op("add_equivalent_class", subject: "Topping", target: "Pizza"))
    assert_equal [":Pizza"], described("Topping")[:equivalent_to]
    assert_equal [":Topping"], described("Pizza")[:equivalent_to]
    apply(op("remove_equivalent_class", subject: "Pizza", target: "Topping"))
    assert_empty described("Topping")[:equivalent_to]
  end

  def test_disjoint_classes_are_added_and_removed
    apply(op("add_disjoint_with", subject: "Pizza", target: "Topping"))
    assert_equal [":Pizza"], described("Topping")[:disjoint_with]
    apply(op("remove_disjoint_with", subject: "Topping", target: "Pizza"))
    assert_empty described("Pizza")[:disjoint_with]
  end

  # CheeseTopping, TomatoTopping and MeatTopping are stated as mutually disjoint in one list.
  def test_leaving_a_group_of_disjoint_classes_keeps_the_rest_disjoint
    apply(op("remove_disjoint_with", subject: "CheeseTopping", target: "TomatoTopping"))
    assert_equal [":MeatTopping"], described("CheeseTopping")[:disjoint_with]
    assert_equal [":MeatTopping"], described("TomatoTopping")[:disjoint_with]
    assert_equal [":CheeseTopping", ":TomatoTopping"], described("MeatTopping")[:disjoint_with]
    assert_empty @p.graph.query({ predicate: RDF.first }).to_a
  end

  def test_inverse_properties_are_added_and_removed_from_either_side
    apply(op("add_inverse_of", subject: "hasTopping", target: "isToppingOf"))
    assert @p.graph.has_statement?(RDF::Statement(@p.resolve("hasTopping"), Ontolin::OWL.inverseOf, @p.resolve("isToppingOf")))
    apply(op("remove_inverse_of", subject: "isToppingOf", target: "hasTopping"))
    assert_empty @p.graph.query({ predicate: Ontolin::OWL.inverseOf }).to_a
  end

  def test_undo_takes_an_expression_back
    apply(op("add_subclass_of", subject: "Pizza", text: "hasTopping some Topping"))
    @p.undo
    assert_empty described("Pizza")[:subclass_of]
  end

  # In a project of several ontologies, the blank nodes of an expression are written with the class they describe.
  def test_an_expression_is_written_to_the_file_of_its_class
    File.write(File.join(@dir, "pz", "ontologies", "extra.ttl"), <<~TTL)
      @prefix : <http://ex.org/extra#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
      :Calzone a owl:Class .
    TTL
    @p.refresh
    apply(op("add_subclass_of", subject: "extra:Calzone", text: ":hasTopping some :CheeseTopping"))
    @p.flush
    assert_match(/someValuesFrom/, File.read(File.join(@dir, "pz", "ontologies", "extra.ttl")))
    refute_match(/CheeseTopping \]/, File.read(File.join(@dir, "pz", "ontologies", "pz.ttl")))
  end

  def test_the_listing_for_the_model_shows_expressions_as_text
    listing = Ontolin::View.new(@p).listing
    assert_includes listing, "rdfs:subClassOf :hasTopping some :TomatoTopping"
  end
end
