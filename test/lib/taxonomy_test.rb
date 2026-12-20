require "test_helper"
require "tmpdir"

# Concept schemes and top concepts, the SKOS checks, and the Excel workbook of a taxonomy.
class TaxonomyTest < Minitest::Test
  FINANCE = <<~TTL.freeze
    @prefix : <http://ex.org/f#> .
    @prefix skos: <http://www.w3.org/2004/02/skos/core#> .

    :Finance a skos:ConceptScheme ; skos:prefLabel "Finance"@en ; skos:hasTopConcept :Revenue .
    :Revenue a skos:Concept ; skos:prefLabel "Revenue"@en ; skos:altLabel "Sales"@en ; skos:inScheme :Finance ; skos:topConceptOf :Finance .
    :NetRevenue a skos:Concept ; skos:prefLabel "Net revenue"@en ; skos:broader :Revenue ; skos:inScheme :Finance .
    :Cost a skos:Concept ; skos:prefLabel "Cost"@en ; skos:inScheme :Finance .
    :Loose a skos:Concept ; skos:prefLabel "Loose"@en .
  TTL

  def setup
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "f.ttl"), FINANCE)
    @p = Ontolin::Project.open(@dir, "f")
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

  def values(subject, property)
    @p.graph.query({ subject: @p.resolve(subject), predicate: @p.resolve(property) }).map { |st| st.object.uri? ? @p.compact(st.object) : st.object.to_s }.sort
  end

  def rules
    Ontolin::SkosCheck.new(@p).issues.map { |issue| [issue.rule, issue.terms.map { |term| @p.compact(term) }] }
  end

  # --- schemes ---

  def test_the_concept_tree_starts_at_the_schemes
    tree = Ontolin::View.new(@p).tree("concept")
    assert_equal [":Finance", ":Loose"], tree.map { |n| n[:id] }
    finance = tree.first
    assert finance[:scheme]
    # The stated top concept, and the concept of the scheme that has no broader concept.
    assert_equal [":Cost", ":Revenue"], finance[:children].map { |n| n[:id] }
    assert_equal [":NetRevenue"], finance[:children].last[:children].map { |n| n[:id] }
    assert_equal [":Finance", ":Revenue"], Ontolin::View.new(@p).entity(@p.resolve("NetRevenue"))[:path].map { |n| n[:id] }
  end

  def test_a_scheme_is_created_and_concepts_are_put_in_it
    apply(op("add_scheme", subject: "Products", text: "Products", lang: "en"),
          op("add_concept", subject: "Hardware", target: "Products", text: "Hardware", lang: "en"),
          op("add_concept", subject: "Laptop", target: "Hardware", text: "Laptop", lang: "en"),
          op("add_in_scheme", subject: "Loose", target: "Products"))
    assert_equal ["skos:ConceptScheme"], values("Products", "rdf:type")
    assert_equal [":Hardware"], values("Products", "skos:hasTopConcept")
    assert_equal [":Products"], values("Hardware", "skos:topConceptOf")
    # A narrower concept is in the schemes of its broader concept.
    assert_equal [":Products"], values("Laptop", "skos:inScheme")
    assert_equal [":Products"], values("Loose", "skos:inScheme")
  end

  def test_top_concepts_are_set_and_unset
    apply(op("add_top_concept", subject: "Cost", target: "Finance"))
    assert_equal [":Cost", ":Revenue"], values("Finance", "skos:hasTopConcept")
    apply(op("remove_top_concept", subject: "Revenue", target: "Finance"))
    assert_equal [":Cost"], values("Finance", "skos:hasTopConcept")
    assert_empty values("Revenue", "skos:topConceptOf")
    assert_equal [":Finance"], values("Revenue", "skos:inScheme")
    # Leaving the scheme also ends being its top concept.
    apply(op("remove_in_scheme", subject: "Cost", target: "Finance"))
    assert_empty values("Finance", "skos:hasTopConcept")
  end

  def test_a_top_concept_put_under_another_concept_moves_down
    apply(op("add_concept", subject: "Profit", target: "Finance", text: "Profit", lang: "en"))
    assert_equal [":Finance"], values("Profit", "skos:topConceptOf")
    apply(op("add_broader", subject: "Profit", target: "Revenue"))
    assert_empty values("Profit", "skos:topConceptOf")
    assert_equal [":Finance"], values("Profit", "skos:inScheme")
    assert_equal [":Revenue"], values("Profit", "skos:broader")
    assert(rules.none? { |rule, _| rule == "top-broader" })
  end

  def test_a_concept_has_several_broader_concepts
    apply(op("add_broader", subject: "NetRevenue", target: "Cost"))
    tree = Ontolin::View.new(@p).tree("concept").first[:children]
    assert_equal [[":NetRevenue"], [":NetRevenue"]], tree.map { |n| n[:children].map { |child| child[:id] } }
    apply(op("remove_broader", subject: "NetRevenue", target: "Revenue"))
    assert_equal [":Cost"], values("NetRevenue", "skos:broader")
  end

  def test_related_and_other_values_are_removed
    apply(op("add_related", subject: "Cost", target: "Revenue"))
    apply(op("remove_related", subject: "Revenue", target: "Cost"))
    assert_empty values("Cost", "skos:related")
    apply(op("add_exact_match", subject: "Cost", target: "http://other.example/Cost"))
    apply(op("remove_property_value", subject: "Cost", property: "skos:exactMatch", target: "http://other.example/Cost"))
    assert_empty values("Cost", "skos:exactMatch")
  end

  # --- from the vocabulary to the model ---

  def test_a_class_stands_for_a_concept
    apply(op("add_class_for_concept", subject: "RevenueRecord", target: "Revenue"),
          op("add_class_for_concept", subject: "NetRevenueRecord", target: "NetRevenue"))
    assert_equal ["owl:Class"], values("NetRevenueRecord", "rdf:type")
    assert_equal ["Net revenue"], values("NetRevenueRecord", "rdfs:label")
    assert_equal [":NetRevenue"], values("NetRevenueRecord", "dcterms:subject")
    # Net revenue is narrower than Revenue, so its class is a subclass of the class of Revenue.
    assert_equal [":RevenueRecord"], values("NetRevenueRecord", "rdfs:subClassOf")
  end

  def test_a_class_is_not_given_the_id_of_its_concept
    changes, = Ontolin::Ops.plan(@p, [op("add_class_for_concept", subject: "Revenue", target: "Revenue"),
                                      op("add_class_for_concept", subject: "Scheme", target: "Finance")])
    assert_match(/needs an id of its own/, changes[0].warnings.first)
    assert_match(/:Finance is not a concept/, changes[1].warnings.first)
    assert changes.all? { |change| change.add.empty? }
  end

  def test_a_term_is_linked_to_its_concept_from_either_side
    apply(op("add_class", subject: "Invoice"),
          op("add_datatype_property", subject: "amount", domain: "Invoice"),
          op("link_concept", subject: "Invoice", target: "Revenue"),
          op("link_concept", subject: "Revenue", target: "amount"))
    assert_equal [":Revenue"], values("Invoice", "dcterms:subject")
    assert_equal [":Revenue"], values("amount", "dcterms:subject")
    apply(op("unlink_concept", subject: "Revenue", target: "Invoice"))
    assert_empty values("Invoice", "dcterms:subject")
    changes, = Ontolin::Ops.plan(@p, [op("link_concept", subject: "Revenue", target: "Cost")])
    assert_match(/both are concepts/, changes[0].warnings.first)
  end

  def test_a_property_is_made_under_another
    apply(op("add_class", subject: "Invoice"),
          op("add_object_property", subject: "refersTo", domain: "Invoice", range: "Invoice"),
          op("add_object_property", subject: "corrects", target: "refersTo"),
          op("add_object_property", subject: "pays", target: "owl:topObjectProperty"))
    assert_equal [":refersTo"], values("corrects", "rdfs:subPropertyOf")
    assert_empty values("pays", "rdfs:subPropertyOf")
  end

  # --- checks ---

  def test_a_tidy_vocabulary_has_one_remark
    assert_equal [["no-scheme", [":Loose"]]], rules
  end

  def test_integrity_conditions_are_errors
    apply(op("add_annotation", subject: "Revenue", property: "skos:prefLabel", text: "Turnover", lang: "en"),
          op("add_annotation", subject: "Cost", property: "skos:altLabel", text: "Cost", lang: "en"),
          op("add_related", subject: "NetRevenue", target: "Revenue"),
          op("add_exact_match", subject: "Cost", target: "http://other.example/Cost"),
          op("add_property_value", subject: "Cost", property: "skos:broadMatch", target: "http://other.example/Cost"))
    errors = Ontolin::SkosCheck.new(@p).issues.select { |issue| issue.level == :error }
    assert_equal %w[S13 S14 S27 S46], errors.map(&:rule).sort
    assert_match(/:Revenue has 2 preferred labels in en/, errors.find { |issue| issue.rule == "S14" }.message)
  end

  def test_a_scheme_named_as_a_broader_concept_is_an_error
    changes = Ontolin::Ops.apply(@p, [op("add_broader", subject: "Cost", target: "Finance")])
    assert_match(/:Finance is a concept scheme, not a concept/, changes.first.warnings.join)
    assert_empty values("Cost", "skos:broader")
    apply(op("add_property_value", subject: "Cost", property: "skos:broader", target: "Finance")) # stated all the same
    assert_includes rules, ["S9", [":Cost", ":Finance"]]
  end

  def test_habits_are_warnings
    Ontolin::Ops.apply(@p, [op("add_concept", subject: "Unnamed"),
                             op("add_broader", subject: "Revenue", target: "NetRevenue"),
                             op("add_top_concept", subject: "Revenue", target: "Finance"),
                             op("add_broader", subject: "Cost", target: "Missing"),
                             op("add_scheme", subject: "Empty", text: "Empty", lang: "en"),
                             op("add_concept", subject: "Income", text: "Revenue", lang: "en"),
                             op("add_in_scheme", subject: "Income", target: "Finance")])
    found = rules
    assert_includes found, ["no-label", [":Unnamed"]]
    assert_includes found, ["cycle", [":Revenue"]]
    assert_includes found, ["cycle", [":NetRevenue"]]
    assert_includes found, ["undefined", [":Cost", ":Missing"]]
    assert_includes found, ["no-top", [":Empty"]]
    assert_includes found, ["same-label", [":Income", ":Revenue"]]
    assert_includes found, ["top-broader", [":Revenue", ":Finance"]]
    assert(Ontolin::SkosCheck.new(@p).issues.none? { |issue| issue.level == :error })
  end

  # --- Excel ---

  def workbook_rows(sheet)
    file = File.join(@dir, "out.xlsx")
    view = Ontolin::View.new(@p)
    terms = { "Concepts" => view.subjects_of("concept"), "Schemes" => view.subjects_of("scheme") }
    File.binwrite(file, Ontolin::Spreadsheet::Export.new(@p, terms).to_xlsx)
    Roo::Excelx.new(file).sheet(sheet).to_a
  end

  def write_workbook(sheets)
    file = File.join(@dir, "in.xlsx")
    package = Axlsx::Package.new
    sheets.each do |name, rows|
      package.workbook.add_worksheet(name: name) { |sheet| rows.each { |row| sheet.add_row(row) } }
    end
    package.serialize(file)
    file
  end

  def test_the_vocabulary_is_exported_as_a_workbook
    assert_equal [%w[id prefLabel@en altLabel@en broader inScheme topConceptOf],
                  [":Cost", "Cost", nil, nil, ":Finance", nil],
                  [":Loose", "Loose", nil, nil, nil, nil],
                  [":NetRevenue", "Net revenue", nil, ":Revenue", ":Finance", nil],
                  [":Revenue", "Revenue", "Sales", nil, ":Finance", ":Finance"]], workbook_rows("Concepts")
    assert_equal [%w[id prefLabel@en], [":Finance", "Finance"]], workbook_rows("Schemes")
  end

  def test_a_workbook_changes_what_its_cells_say_and_nothing_else
    file = write_workbook("Concepts" => [
      %w[id prefLabel@en prefLabel@ja altLabel@en broader],
      [":Revenue", "Turnover", "売上", "Sales\nIncome", nil],
      [":NetRevenue", "Net revenue", nil, nil, ":Cost, :Revenue"],
      [":Margin", "Margin", "利益率", nil, ":Revenue"]
    ])
    result = Ontolin::Spreadsheet::Import.new(@p, file).run
    assert_equal [3, 1], [result.rows, result.created]
    assert_equal %w[Turnover 売上], values("Revenue", "skos:prefLabel")
    assert_equal %w[Income Sales], values("Revenue", "skos:altLabel")
    assert_equal [":Cost", ":Revenue"], values("NetRevenue", "skos:broader")
    assert_equal ["skos:Concept"], values("Margin", "rdf:type")
    assert_equal [":Revenue"], values("Margin", "skos:broader")
    # Columns and rows the workbook does not have stay as they were.
    assert_equal [":Finance"], values("Revenue", "skos:inScheme")
    assert_equal ["Cost"], values("Cost", "skos:prefLabel")
    # One Undo takes the whole import back.
    @p.undo
    assert_equal ["Revenue"], values("Revenue", "skos:prefLabel")
    assert_empty values("Margin", "rdf:type")
  end

  def test_an_exported_workbook_imports_without_changes
    file = File.join(@dir, "same.xlsx")
    view = Ontolin::View.new(@p)
    terms = { "Concepts" => view.subjects_of("concept"), "Schemes" => view.subjects_of("scheme") }
    File.binwrite(file, Ontolin::Spreadsheet::Export.new(@p, terms).to_xlsx)
    result = Ontolin::Spreadsheet::Import.new(@p, file).run
    assert_equal [5, 0, 0, 0], [result.rows, result.created, result.added, result.removed]
  end

  def test_a_workbook_that_cannot_be_read_is_refused_with_the_place
    file = write_workbook("Concepts" => [%w[id colour], [":Revenue", "red"]])
    error = assert_raises(Ontolin::Error) { Ontolin::Spreadsheet::Import.new(@p, file).run }
    assert_match(/unknown column "colour"/, error.message)
    file = write_workbook("Concepts" => [%w[id broader], [":Revenue", "nope:Thing"]])
    error = assert_raises(Ontolin::Error) { Ontolin::Spreadsheet::Import.new(@p, file).run }
    assert_match(/\Asheet Concepts, row 2: unknown prefix: nope \(the prefixes here are /, error.message)
    File.write(File.join(@dir, "junk.xlsx"), "not a workbook")
    assert_raises(Ontolin::Error) { Ontolin::Spreadsheet::Import.new(@p, File.join(@dir, "junk.xlsx")).run }
  end
end
