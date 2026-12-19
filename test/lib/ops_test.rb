require "test_helper"
require "tmpdir"

class OpsTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    FileUtils.cp(Rails.root.join("test/fixtures/files/sample.ttl"), File.join(@dir, "s.ttl"))
    @p = Ontolin::Project.new(@dir, "s")
  end

  def teardown
    @p.flush # let the background write finish
    FileUtils.rm_rf(@dir)
  end

  def op(action, **f) = { "action" => action }.merge(f.transform_keys(&:to_s))

  def test_resolve_and_compact
    assert_equal "http://example.org/sample#Customer", @p.resolve("Customer").to_s
    assert_equal "http://example.org/sample#Customer", @p.resolve(":Customer").to_s
    assert_equal "http://www.w3.org/2001/XMLSchema#date", @p.resolve("xsd:date").to_s
    assert_equal "https://schema.org/Person", @p.resolve("https://schema.org/Person").to_s
    assert_equal ":Customer", @p.compact(@p.resolve("Customer"))
    assert_raises(Ontolin::Error) { @p.resolve("nope:X") }
  end

  def test_later_ops_see_earlier_ones
    changes, = Ontolin::Ops.plan(@p, [
      op("add_class", subject: "Corporation", target: "Customer", text: "法人", lang: "ja"),
      op("add_datatype_property", subject: "corporateNumber", domain: "Corporation", text: "法人番号", lang: "ja")
    ])
    assert_empty changes.flat_map(&:warnings)
    assert_includes Ontolin::Ops.to_json_changes(@p, changes)[1][:add], ':corporateNumber <http://www.w3.org/2000/01/rdf-schema#range> xsd:string .'.sub("<http://www.w3.org/2000/01/rdf-schema#range>", "rdfs:range")
  end

  def test_unknown_reference_warns
    changes, = Ontolin::Ops.plan(@p, [op("add_class", subject: "Vip", target: "Premium")])
    assert_equal [":Premium is not defined yet"], changes[0].warnings
  end

  def test_invalid_op_is_skipped
    changes, graph = Ontolin::Ops.plan(@p, [op("add_broader", subject: "NetRevenue"), op("bogus", subject: "X")])
    assert_equal 2, changes.size
    assert changes.all? { |c| c.add.empty? && c.warnings.any? }
    assert_equal @p.graph.count, graph.count
  end

  def test_set_label_replaces_same_language_only
    Ontolin::Ops.apply(@p, [op("set_label", subject: "Revenue", text: "売上", lang: "ja"),
                             op("set_label", subject: "Revenue", text: "Turnover", lang: "en")])
    labels = @p.graph.query({ subject: @p.resolve("Revenue"), predicate: Ontolin::SKOS.prefLabel }).map { |s| s.object.to_s }.sort
    assert_equal %w[Turnover 売上], labels
  end

  def test_set_label_keeps_the_property_the_term_already_uses
    File.write(File.join(@dir, "g.ttl"), <<~TTL)
      @prefix : <http://example.org/g#> .
      @prefix owl: <http://www.w3.org/2002/07/owl#> .
      @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
      :Person a owl:Class ; skos:prefLabel "Person"@en .
    TTL
    g = Ontolin::Project.new(@dir, "g")
    Ontolin::Ops.apply(g, [op("set_label", subject: "Person", text: "Human", lang: "en"),
                         op("set_label", subject: "Person", text: "人", lang: "ja")])
    g.flush
    person = g.resolve("Person")
    assert_equal %w[Human 人], g.graph.query({ subject: person, predicate: Ontolin::SKOS.prefLabel }).map { |s| s.object.to_s }.sort
    assert_empty g.graph.query({ subject: person, predicate: Ontolin::RDFS.label }).to_a
  end

  def test_annotations_are_added_replaced_and_removed_one_value_at_a_time
    party = @p.resolve("Party")
    comments = -> { @p.graph.query({ subject: party, predicate: Ontolin::RDFS.comment }).map { |s| [s.object.to_s, s.object.language.to_s] }.sort }
    Ontolin::Ops.apply(@p, [op("add_annotation", subject: "Party", property: "rdfs:comment", text: "First", lang: "en"),
                          op("add_annotation", subject: "Party", property: "rdfs:comment", text: "Second", lang: "en")])
    assert_equal [%w[First en], %w[Second en]], comments.call
    Ontolin::Ops.apply(@p, [op("replace_annotation", subject: "Party", property: "rdfs:comment", old_text: "First", old_lang: "en", text: "一つ目", lang: "ja")])
    assert_equal [%w[Second en], %w[一つ目 ja]], comments.call
    Ontolin::Ops.apply(@p, [op("remove_annotation", subject: "Party", property: "rdfs:comment", text: "Second", lang: "en")])
    assert_equal [%w[一つ目 ja]], comments.call
    missing, = Ontolin::Ops.plan(@p, [op("remove_annotation", subject: "Party", property: "rdfs:comment", text: "Nope", lang: "en")])
    assert_empty missing[0].remove
    assert_match(/not found/, missing[0].warnings.first)
  end

  def test_a_property_and_its_inverse_are_one_link
    File.write(File.join(@dir, "i.ttl"), <<~TTL)
      @prefix : <http://example.org/i#> .
      @prefix owl: <http://www.w3.org/2002/07/owl#> .
      @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :Pizza a owl:Class . :Base a owl:Class . :Shop a owl:Class .
      :hasBase a owl:ObjectProperty ; rdfs:domain :Pizza ; rdfs:range :Base .
      :isBaseOf a owl:ObjectProperty ; owl:inverseOf :hasBase ; rdfs:domain :Base ; rdfs:range :Pizza .
      :sells a owl:ObjectProperty ; rdfs:domain :Shop ; rdfs:range :Pizza .
    TTL
    i = Ontolin::Project.new(@dir, "i")
    links = ->(id) { Ontolin::View.new(i).entity(i.resolve(id))[:links].transform_values { |rows| rows.map { |r| [r[:p][:id], r[:node][:id]] } } }
    assert_equal({ out: [[":isBaseOf", ":Pizza"]], in: [] }, links.call("Base"))
    assert_equal({ out: [[":hasBase", ":Base"]], in: [[":sells", ":Shop"]] }, links.call("Pizza"))
  end

  def test_disjoint_with_includes_all_disjoint_classes_groups
    File.write(File.join(@dir, "d.ttl"), <<~TTL)
      @prefix : <http://example.org/d#> .
      @prefix owl: <http://www.w3.org/2002/07/owl#> .
      :Hot a owl:Class . :Medium a owl:Class . :Mild a owl:Class . :Sweet a owl:Class ; owl:disjointWith :Mild .
      [ a owl:AllDisjointClasses ; owl:members (:Hot :Medium :Mild) ] .
    TTL
    d = Ontolin::Project.new(@dir, "d")
    disjoint = Ontolin::View.new(d).entity(d.resolve("Mild"))[:axioms][:disjoint_with].map { |tokens| tokens.map { |t| t[:id] } }
    assert_equal [[":Sweet"], [":Hot"], [":Medium"]], disjoint
  end

  def test_rename_moves_all_triples_and_undo_restores
    Ontolin::Ops.apply(@p, [op("rename", subject: "Customer", target: "Client")])
    @p.flush
    p2 = Ontolin::Project.new(@dir, "s")
    refute p2.defined?(p2.resolve("Customer"))
    assert p2.graph.has_statement?(RDF::Statement(p2.resolve("placedBy"), Ontolin::RDFS.range, p2.resolve("Client")))
    p2.undo
    assert p2.defined?(p2.resolve("Customer"))
    @p.undo
    assert @p.defined?(@p.resolve("Customer"))
  end

  def test_base_is_inferred_without_default_prefix
    File.write(File.join(@dir, "x.ttl"), "<https://schema.org/Thing> a <http://www.w3.org/2000/01/rdf-schema#Class> .\n<https://schema.org/Person> <http://www.w3.org/2000/01/rdf-schema#subClassOf> <https://schema.org/Thing> .\n")
    x = Ontolin::Project.new(@dir, "x")
    assert_equal "https://schema.org/", x.base
    assert_equal "https://schema.org/Person", x.resolve("Person").to_s
  end

  def test_subclass_of_thing_is_implied
    changes, = Ontolin::Ops.plan(@p, [op("add_class", subject: "Place", target: "owl:Thing")])
    refute changes[0].add.any? { |st| st.predicate == Ontolin::RDFS.subClassOf }
    e = Ontolin::View.new(@p).entity(@p.resolve("Party"))
    assert_equal ["owl:Thing"], e[:path].map { |n| n[:id] }
    thing = Ontolin::View.new(@p).entity(Ontolin::OWL.Thing)
    assert_includes thing[:subclasses].map { |n| n[:id] }, ":Order"
  end

  def test_external_superclasses_stay_in_tree
    File.write(File.join(@dir, "e.ttl"), <<~TTL)
      @prefix : <http://ex.org/a#> . @prefix x: <http://ex.org/x#> .
      @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :View a owl:Class ; rdfs:subClassOf x:MetaModel .
      x:MetaModel rdfs:subClassOf x:Top .
      x:Unused a owl:Class .
    TTL
    e = Ontolin::Project.new(@dir, "e")
    top = Ontolin::View.new(e).tree("class").first[:children]
    assert_equal ["x:Top"], top.map { |n| n[:id] }
    assert_equal ["x:MetaModel"], top[0][:children].map { |n| n[:id] }
    assert_equal [":View"], top[0][:children][0][:children].map { |n| n[:id] }
    assert_equal "x:MetaModel", top[0][:children][0][:label]
  end

  def test_undeclared_namespace_is_shown_by_name
    File.write(File.join(@dir, "n.ttl"), "@prefix : <http://ex.org/a#> .
:View <http://www.w3.org/2000/01/rdf-schema#subClassOf> <http://ex.org/archimeo/iso42010#ADMetaModel> .
")
    n = Ontolin::Project.new(@dir, "n")
    top = Ontolin::View.new(n).tree("class").first[:children]
    assert_equal ["ADMetaModel"], top.map { |x| x[:label] }
    assert_equal "<http://ex.org/archimeo/iso42010#ADMetaModel>", top[0][:id]
  end

  def test_class_expressions_in_manchester_syntax
    File.write(File.join(@dir, "pz.ttl"), <<~TTL)
      @prefix : <http://ex.org/p#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :Margherita a owl:Class ; rdfs:subClassOf :NamedPizza ,
        [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:someValuesFrom :TomatoTopping ] ,
        [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:allValuesFrom [ a owl:Class ; owl:unionOf ( :Mozzarella :TomatoTopping ) ] ] .
      :Cheesey a owl:Class ; owl:equivalentClass [ a owl:Class ; owl:intersectionOf ( :Pizza [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:minQualifiedCardinality 2 ; owl:onClass :Cheese ] ) ] .
    TTL
    pz = Ontolin::Project.new(@dir, "pz")
    v = Ontolin::View.new(pz)
    text = ->(ts) { ts.map { |t| t[:kw] || t[:text] || t[:literal] || t[:label] }.join(" ") }
    sub = v.axioms(pz.resolve("Margherita"))[:subclass_of].map(&text).sort
    assert_equal ["NamedPizza", "hasTopping only ( Mozzarella or TomatoTopping )", "hasTopping some TomatoTopping"], sub
    assert_equal ["Pizza and ( hasTopping min 2 Cheese )"], v.axioms(pz.resolve("Cheesey"))[:equivalent_to].map(&text)
    # As in Protégé's asserted hierarchy, a class equivalent to "Pizza and ..." sits under Pizza.
    pizza = v.tree("class").first[:children].find { |n| n[:id] == ":Pizza" }
    assert_equal [":Cheesey"], pizza[:children].map { |n| n[:id] }
    assert_equal [":Pizza"], v.entity(pz.resolve("Cheesey"))[:path].drop(1).map { |n| n[:id] }
  end

  def test_label_mode_uses_preferred_languages_only
    File.write(File.join(@dir, "l.ttl"), <<~TTL)
      @prefix : <http://ex.org/l#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :PizzaBase a owl:Class ; rdfs:label "BaseDaPizza"@pt .
      :Food a owl:Class .
      :Topping a owl:Class ; rdfs:label "Topping"@en , "トッピング"@ja .
    TTL
    l = Ontolin::Project.new(@dir, "l")
    shown = ->(lang) { Ontolin::View.new(l, lang: lang, render: "label").tree("class").first[:children].map { |n| n[:label] } }
    assert_equal %w[Food PizzaBase トッピング], shown.call("ja").sort
    assert_equal %w[Food PizzaBase Topping], shown.call("de").sort
  end

  def test_labels_come_from_the_first_property_that_has_one
    File.write(File.join(@dir, "o.ttl"), <<~TTL)
      @prefix : <http://ex.org/o#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
      :code a owl:AnnotationProperty .
      :Both a owl:Class ; skos:prefLabel "Preferred"@en ; rdfs:label "Plain"@en ; :code "B-1" .
      :OnlyPlain a owl:Class ; rdfs:label "Only plain"@en .
    TTL
    o = Ontolin::Project.new(@dir, "o")
    shown = ->(*props) { Ontolin::View.new(o, render: "label", label_props: props.map { |id| o.resolve(id) }).tree("class").first[:children].map { |n| n[:label] }.sort }
    assert_equal ["Only plain", "Preferred"], shown.call
    assert_equal ["Only plain", "Plain"], shown.call("rdfs:label", "skos:prefLabel")
    assert_equal ["B-1", "Only plain"], shown.call(":code", "rdfs:label")
    assert_equal ["B-1", "OnlyPlain"], shown.call(":code")
    assert_equal %w[skos:prefLabel rdfs:label :code], Ontolin::View.new(o).label_candidates.first(3)
  end

  def write_base_and_zoo
    File.write(File.join(@dir, "base.ttl"), <<~TTL)
      @prefix : <http://ex.org/base#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      <http://ex.org/base> a owl:Ontology .
      :Animal a owl:Class ; rdfs:label "Animal"@en ; rdfs:subClassOf [ a owl:Restriction ; owl:onProperty :eats ; owl:someValuesFrom :Food ] .
      :Food a owl:Class .
      :eats a owl:ObjectProperty .
    TTL
    File.write(File.join(@dir, "zoo.ttl"), <<~TTL)
      @prefix : <http://ex.org/zoo#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
      :Keeper a owl:Class .
    TTL
  end

  def test_an_included_project_is_read_but_not_copied
    write_base_and_zoo
    zoo = Ontolin::Project.new(@dir, "zoo")
    assert_empty zoo.included
    changes = Ontolin::Ops.apply(zoo, [op("add_include", target: "base")])
    assert_equal ["<http://ex.org/zoo> a owl:Ontology .", "<http://ex.org/zoo> owl:imports <http://ex.org/base> ."],
                 Ontolin::Ops.to_json_changes(zoo, changes)[0][:add].map { |l| l.sub("<http://www.w3.org/1999/02/22-rdf-syntax-ns#type>", "a").sub("rdf:type", "a") }
    assert_equal ["base"], zoo.included.map(&:name)

    # Its terms go by the project's name here and can be referred to.
    Ontolin::Ops.apply(zoo, [op("add_class", subject: "Dog", target: "base:Animal")])
    view = Ontolin::View.new(zoo)
    top = view.tree("class").first[:children]
    animal = top.find { |n| n[:id] == "base:Animal" }
    assert_equal "base", animal[:from]
    assert_equal [":Dog"], animal[:children].map { |n| n[:id] }
    assert_nil top.find { |n| n[:id] == ":Keeper" }[:from]
    assert_equal ["base:eats"], view.tree("object_property").first[:children].map { |n| n[:id] }
    assert_equal ["base:eats some base:Food"], view.entity(zoo.resolve("base:Animal"))[:axioms][:subclass_of].map { |tokens| tokens.map { |t| t[:id] || t[:kw] }.join(" ") }

    # They stay in their own project.
    zoo.flush
    turtle = File.read(File.join(@dir, "zoo.ttl"))
    assert_includes turtle, "owl:imports"
    refute_includes turtle, "eats"
    assert_equal 0, zoo.graph.query({ subject: zoo.resolve("base:Animal") }).count

    Ontolin::Ops.apply(zoo, [op("remove_include", target: "base")])
    assert_empty zoo.included
    assert_nil Ontolin::View.new(zoo).tree("class").first[:children].find { |n| n[:iri] == "http://ex.org/base#Animal" }[:from]
    assert_includes Ontolin::Ops.plan(zoo, [op("remove_include", target: "base")])[0][0].warnings, "base is not included"
    zoo.flush
  end

  def test_imports_that_name_no_project_are_reported
    File.write(File.join(@dir, "m.ttl"), <<~TTL)
      @prefix : <http://ex.org/m#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
      <http://ex.org/m> a owl:Ontology ; owl:imports <http://ex.org/elsewhere> .
    TTL
    m = Ontolin::Project.new(@dir, "m")
    assert_empty m.included
    assert_equal ["http://ex.org/elsewhere"], m.missing_imports.map(&:to_s)
  end

  def test_property_trees_like_protege
    File.write(File.join(@dir, "pp.ttl"), <<~TTL)
      @prefix : <http://ex.org/pp#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :hasIngredient a owl:ObjectProperty , owl:TransitiveProperty .
      :hasTopping a owl:ObjectProperty ; rdfs:subPropertyOf :hasIngredient .
      :hasCalories a owl:DatatypeProperty .
      :note a owl:AnnotationProperty .
    TTL
    pp = Ontolin::Project.new(@dir, "pp")
    v = Ontolin::View.new(pp)
    obj = v.tree("object_property")
    assert_equal ["owl:topObjectProperty"], obj.map { |n| n[:id] }
    assert_equal [":hasIngredient"], obj[0][:children].map { |n| n[:id] }
    assert_equal [":hasTopping"], obj[0][:children][0][:children].map { |n| n[:id] }
    assert_equal [":hasCalories"], v.tree("datatype_property")[0][:children].map { |n| n[:id] }
    # The file's own annotation property, plus the built-in ones Protégé always lists.
    assert_equal %w[:note owl:backwardCompatibleWith owl:deprecated owl:incompatibleWith owl:priorVersion owl:versionInfo
                    rdfs:comment rdfs:isDefinedBy rdfs:label rdfs:seeAlso], v.tree("annotation_property").map { |n| n[:id] }
    assert_equal %w[annotation_property builtin], v.entity(Ontolin::RDFS.label)[:kinds]
    assert_equal %w[owl:topObjectProperty :hasIngredient], v.entity(pp.resolve("hasTopping"))[:path].map { |n| n[:id] }
  end

  def test_delete_entity
    Ontolin::Ops.apply(@p, [op("delete_entity", subject: "Revenue")])
    assert_empty @p.graph.query({ object: @p.resolve("Revenue") }).to_a
  end

  def test_trees
    v = Ontolin::View.new(@p)
    roots = v.tree("class")
    assert_equal ["owl:Thing"], roots.map { |n| n[:id] }
    party = roots.first[:children].find { |n| n[:id] == ":Party" }
    assert_equal [":Customer"], party[:children].map { |c| c[:id] }
    assert_equal [":NetRevenue"], v.tree("concept").first[:children].map { |c| c[:id] }
    assert_includes v.listing, ':Revenue | (concept)'
  end

  def test_label_prefers_reader_language_then_untagged_then_english
    File.write(File.join(@dir, "l.ttl"), <<~TTL)
      @prefix : <http://example.org/l#> .
      @prefix owl: <http://www.w3.org/2002/07/owl#> .
      @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :A a owl:Class ; rdfs:label "A en"@en, "A plain", "A ja"@ja .
      :B a owl:Class ; rdfs:label "B en"@en, "B plain" .
      :C a owl:Class ; rdfs:label "C en"@en, "C pt"@pt .
    TTL
    l = Ontolin::Project.new(@dir, "l")
    v = Ontolin::View.new(l, lang: "ja", render: "label")
    assert_equal ["A ja", "B plain", "C en"], %w[A B C].map { |n| v.label(l.resolve(n)) }
  end
end
