require "test_helper"
require "tmpdir"

# The pages that edit a class description and a taxonomy, check it, and exchange it with Excel.
class EditingTest < ActionDispatch::IntegrationTest
  SHOP = <<~TTL.freeze
    @prefix : <http://ex.org/shop#> .
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
    @prefix skos: <http://www.w3.org/2004/02/skos/core#> .

    :Pizza a owl:Class .
    :CheeseTopping a owl:Class ; owl:disjointWith :Pizza .
    :hasTopping a owl:ObjectProperty ; owl:inverseOf :isToppingOf .
    :isToppingOf a owl:ObjectProperty .
    :Margherita a owl:Class ; rdfs:subClassOf :Pizza ,
      [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:someValuesFrom :CheeseTopping ] .

    :Menu a skos:ConceptScheme ; skos:prefLabel "Menu"@en ; skos:hasTopConcept :Food .
    :Food a skos:Concept ; skos:prefLabel "Food"@en ; skos:inScheme :Menu ; skos:topConceptOf :Menu .
    :Drink a skos:Concept ; skos:prefLabel "Drink"@en ; skos:inScheme :Menu .
    :Soup a skos:Concept ; skos:prefLabel "Soup"@en , "Broth"@en ; skos:broader :Food , :Drink ; skos:inScheme :Menu .
  TTL

  setup do
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    File.write(File.join(@dir, "shop.ttl"), SHOP)
    @configured_dir = Rails.configuration.x.data_dir
    Rails.configuration.x.data_dir = @dir
  end

  teardown do
    Ontolin::Project.list(@dir).each { |name| Ontolin::Project.open(@dir, name).flush }
    Rails.configuration.x.data_dir = @configured_dir
    FileUtils.rm_rf(@dir)
  end

  # Posts one op as a dialog does, and approves the change it comes back with.
  def propose_and_apply(op)
    post project_review_path("shop"), params: { op: op }
    assert_select ".warn", count: 0
    proposed = css_select("input[name='ops[]']").first["value"]
    post project_changes_path("shop"), params: { ops: [proposed] }
    assert_response :see_other
  end

  test "a change approved twice is written once, and the second approval says why" do
    post project_review_path("shop"), params: { op: { action: "add_broader", subject: ":Drink", target: ":Food" } }
    proposed = css_select("input[name='ops[]']").first["value"]
    post project_changes_path("shop"), params: { ops: [proposed] }
    assert_response :see_other
    post project_changes_path("shop"), params: { ops: [proposed] }, as: :turbo_stream
    assert_response :unprocessable_entity
    assert_match(/Not applied: nothing to change/, response.body)
  end

  test "a concept dragged in the tree moves" do
    get project_tree_path("shop", "concepts"), headers: { "Turbo-Frame" => "tree-concepts" }
    assert_select ".row[data-id=':Menu'][data-drop]:not([draggable])"
    frame = css_select("turbo-frame[src]").first # the level below the scheme loads when it is opened
    get frame["src"], headers: { "Turbo-Frame" => frame["id"] }
    assert_select ".row[data-id=':Food'][data-drop][draggable=true]"
    post project_review_path("shop"), params: { move: { term: ":Food", from: ":Menu", to: ":Drink" } }
    assert_equal %w[add_broader], css_select("input[name='ops[]']").map { |input| JSON.parse(input["value"])["action"] }
    post project_review_path("shop"), params: { move: { term: ":Soup", from: ":Food", to: ":Menu" } }
    assert_equal %w[remove_broader add_top_concept], css_select("input[name='ops[]']").map { |input| JSON.parse(input["value"])["action"] }
    post project_changes_path("shop"), params: { ops: css_select("input[name='ops[]']").map { |input| input["value"] } }
    get project_entity_path("shop", ":Soup")
    assert_equal ["Drink"], rows("Broader")
    post project_review_path("shop"), params: { move: { term: ":Food", from: ":Menu", to: ":Food" } }, as: :turbo_stream
    assert_response :unprocessable_entity
  end

  test "a class dragged in the tree moves" do
    post project_review_path("shop"), params: { move: { term: ":Margherita", from: ":Pizza", to: ":CheeseTopping" } }
    assert_equal %w[remove_subclass_of add_subclass_of], css_select("input[name='ops[]']").map { |input| JSON.parse(input["value"])["action"] }
    post project_review_path("shop"), params: { move: { term: ":Margherita", from: ":Pizza", to: "owl:Thing" } }
    assert_equal %w[remove_subclass_of], css_select("input[name='ops[]']").map { |input| JSON.parse(input["value"])["action"] }
  end

  test "synonyms are added one per line" do
    post project_review_path("shop"), params: { op: { action: "add_annotation", subject: ":Drink", property: "skos:altLabel", text: "Beverage\nSoda, pop\n", lang: "en" } }
    assert_equal ["Beverage", "Soda, pop"], css_select("input[name='ops[]']").map { |input| JSON.parse(input["value"])["text"] }
    post project_review_path("shop"), params: { op: { action: "add_annotation", subject: ":Drink", property: "skos:definition", text: "A liquid.\nFor drinking.", lang: "en" } }
    assert_select "input[name='ops[]']", 1
  end

  test "a class for a concept goes to an ontology of its own" do
    post ontology_project_path("shop"), params: { name: "model" }
    assert_redirected_to project_path("shop")
    follow_redirect!
    assert_select ".include-list code", "http://ex.org/shop/model"
    post project_review_path("shop"), params: { op: { action: "add_class_for_concept", subject: "model:Food", target: ":Food" } }
    assert_select ".change-file", "ontologies/model.ttl"
    post project_review_path("shop"), params: { op: { action: "add_alt_label", subject: ":Food", text: "Meal", lang: "en" } }
    assert_select ".change-file", "ontologies/shop.ttl"
    propose_and_apply(action: "add_class_for_concept", subject: "model:Food", target: ":Food")
    Ontolin::Project.open(@dir, "shop").flush
    assert_match(/:Food a owl:Class/, File.read(File.join(@dir, "shop", "ontologies", "model.ttl")))
    get project_entity_path("shop", "model:Food")
    assert_select "h1", "model:Food"
    post ontology_project_path("shop"), params: { name: "model" }, as: :turbo_stream
    assert_response :unprocessable_entity

    # The menu exports the project as a whole; the list of ontologies exports one file.
    get project_path("shop")
    assert_equal ["Export (.zip)"], css_select(".menu-item").map(&:text).grep(/Export/)
    assert_select ".include-list a[href=?]", export_project_path("shop", ontology: "model", format: :ttl), "Export"
    get export_project_path("shop", format: :zip)
    assert_equal "application/zip", response.media_type
    entries = Zip::InputStream.open(StringIO.new(response.body)) { |zip| Array.new(3) { zip.get_next_entry&.name } }
    assert_equal ["catalog-v001.xml", "ontologies/model.ttl", "ontologies/shop.ttl"], entries.compact.sort

    # Emptied again, the ontology still says what its namespace is.
    post undo_project_changes_path("shop")
    get export_project_path("shop", ontology: "model", format: :ttl)
    assert_equal "@prefix : <http://ex.org/shop/model#> .\n", response.body
  end

  test "a new ontology takes the terms that are named in its namespace already" do
    propose_and_apply(action: "rename", subject: ":Drink", target: "http://ex.org/shop/concept#Drink")
    project = Ontolin::Project.open(@dir, "shop")
    project.flush
    assert_match(%r{<http://ex.org/shop/concept#Drink> a skos:Concept}, File.read(File.join(@dir, "shop", "ontologies", "shop.ttl")))
    post ontology_project_path("shop"), params: { name: "concept" }
    project.flush
    assert_match(/^:Drink a skos:Concept/, File.read(File.join(@dir, "shop", "ontologies", "concept.ttl")))
    shop = File.read(File.join(@dir, "shop", "ontologies", "shop.ttl"))
    assert_no_match(/Drink> a skos:Concept|^concept:Drink a/, shop)
    assert_match(/skos:broader :Food,\s+concept:Drink;/, shop) # Soup, which stays, points at it by its prefix
    get project_entity_path("shop", "concept:Drink")
    assert_select "h1", "concept:Drink"
  end

  test "a class page lists its properties, with those of the classes above it" do
    propose_and_apply(action: "add_object_property", subject: "servedWith", domain: ":Pizza", range: ":CheeseTopping")
    propose_and_apply(action: "add_datatype_property", subject: "price", domain: ":Margherita")
    get project_entity_path("shop", ":Margherita")
    assert_equal ["price → xsd:string", "servedWith → CheeseTopping from Pizza"], rows("Properties").map { |row| row.gsub(/\s+/, " ") }
  end

  test "a scheme is not a broader concept" do
    post project_review_path("shop"), params: { op: { action: "add_broader", subject: ":Drink", target: ":Menu" } }
    assert_select ".warn", /:Menu is a concept scheme, not a concept/
    assert_select "input[name='ops[]']:not([disabled])", 0
  end

  def group(name)
    css_select("details.group").find { |details| details.at("summary").text.strip.start_with?(name) }
  end

  # The values of a group as text. The words of a class expression are separate elements, spaced by the style sheet.
  def rows(name)
    items = group(name)&.css("li") || []
    items.map do |row|
      words = row.css(".expr > *")
      words.any? ? words.map(&:text).join(" ") : row.text.strip
    end
  end

  test "a restriction is added, edited and removed from the class description" do
    get project_entity_path("shop", ":Margherita")
    assert_equal ["Pizza", "hasTopping some CheeseTopping"], rows("SubClass of")
    assert_select ".panel h2 button[popovertarget=dlg-describe]", "Add"
    assert_select "#dlg-describe select[name='op[action]'] option", count: 3
    # Each expression has its text in an edit dialog, and a remove button.
    assert_select "#dlg-expression-2 input[name='op[old_text]'][value=':hasTopping some :CheeseTopping']"
    assert_select "#dlg-expression-2 input[name='op[text]'][value=':hasTopping some :CheeseTopping']"
    assert_select group("SubClass of"), ".row-tools button[title=Remove]", count: 2

    post project_review_path("shop"), params: { op: { action: "add_subclass_of", subject: ":Margherita", text: "hasTopping only CheeseTopping" } }
    assert_select ".diff .add", /owl:allValuesFrom :CheeseTopping/
    propose_and_apply(action: "add_subclass_of", subject: ":Margherita", text: "hasTopping only CheeseTopping")
    propose_and_apply(action: "replace_class_expression", subject: ":Margherita", property: "rdfs:subClassOf",
                      old_text: ":hasTopping some :CheeseTopping", text: ":hasTopping min 1 :CheeseTopping")
    propose_and_apply(action: "remove_subclass_of", subject: ":Margherita", text: ":hasTopping only :CheeseTopping")
    get project_entity_path("shop", ":Margherita")
    assert_equal ["Pizza", "hasTopping min 1 CheeseTopping"], rows("SubClass of")
  end

  test "a wrong expression is explained instead of saved" do
    post project_review_path("shop"), params: { op: { action: "add_subclass_of", subject: ":Margherita", text: "hasTopping some" } }
    assert_select ".warn", /expected a class or a property but found the end/
    assert_select "input[name='ops[]'][disabled]"
  end

  test "equivalent and disjoint classes are edited from the description" do
    propose_and_apply(action: "add_equivalent_class", subject: ":Margherita", text: "Pizza and (hasTopping some CheeseTopping)")
    get project_entity_path("shop", ":Margherita")
    assert_equal ["Pizza and ( hasTopping some CheeseTopping )"], rows("Equivalent to")

    # Disjointness is shown, and taken back, from either class.
    get project_entity_path("shop", ":Pizza")
    assert_equal ["CheeseTopping"], rows("Disjoint with")
    propose_and_apply(action: "remove_disjoint_with", subject: ":Pizza", text: ":CheeseTopping")
    propose_and_apply(action: "add_disjoint_with", subject: ":Pizza", text: "Margherita")
    get project_entity_path("shop", ":Pizza")
    assert_equal ["Margherita"], rows("Disjoint with")
  end

  test "the inverse of a property is shown on both properties and edited from either" do
    get project_entity_path("shop", ":isToppingOf")
    assert_equal ["hasTopping"], rows("Inverse of")
    assert_select "#dlg-describe input[name='op[action]'][value=add_inverse_of]"
    propose_and_apply(action: "remove_inverse_of", subject: ":isToppingOf", target: ":hasTopping")
    get project_entity_path("shop", ":hasTopping")
    assert_empty rows("Inverse of")
  end

  test "a scheme lists its top concepts and takes new ones" do
    get project_path("shop")
    assert_select ".panel h2", /Concept schemes/
    assert_select ".tab", text: /Concepts\s*4/ # Soup is listed under both of its broader concepts
    get project_tree_path("shop", "concepts")
    assert_equal ["Menu"], css_select(".tree > li > details > summary .name").map(&:text)

    get project_entity_path("shop", ":Menu")
    assert_equal %w[Food], rows("Top concepts")
    assert_select ".toolbar button[popovertarget=dlg-child]", "Top concept"
    propose_and_apply(action: "add_top_concept", subject: ":Drink", target: ":Menu")
    propose_and_apply(action: "add_concept", subject: "Dessert", target: ":Menu", text: "Dessert", lang: "en")
    get project_entity_path("shop", ":Menu")
    assert_equal %w[Dessert Drink Food], rows("Top concepts").sort

    propose_and_apply(action: "add_scheme", subject: "Allergens", text: "Allergens", lang: "en")
    get project_entity_path("shop", ":Allergens")
    assert_select ".kind", "scheme"
  end

  test "a concept under several broader concepts is edited one parent at a time" do
    get project_entity_path("shop", ":Soup")
    assert_equal %w[Food Drink].sort, rows("Broader").sort
    assert_select group("Broader"), ".row-tools button[title=Remove]", count: 2
    assert_select "#dlg-describe select[name='op[action]'] option", text: "Broader"
    assert_equal %w[Menu Food], css_select(".crumbs a").map(&:text)

    propose_and_apply(action: "remove_broader", subject: ":Soup", target: ":Drink")
    get project_entity_path("shop", ":Soup")
    assert_equal %w[Food], rows("Broader")
  end

  test "properties and individuals are made from the page of their class" do
    get project_entity_path("shop", ":Pizza")
    assert_equal %w[Subclass Property Individual Constraint Rename Delete], css_select(".toolbar button").map(&:text)
    assert_select "#dlg-property input[name='op[domain]'][value=':Pizza']"
    assert_select "#dlg-property select[name='op[action]'] option", count: 2
    assert_select "#dlg-individual input[name='op[action]'][value=add_individual]"

    propose_and_apply(action: "add_datatype_property", subject: "price", domain: ":Pizza", range: "xsd:decimal", text: "price", lang: "en")
    propose_and_apply(action: "add_individual", subject: "TodaysSpecial", target: ":Pizza")
    get project_entity_path("shop", ":price")
    assert_select ".signature .box", text: "Pizza"
    assert_select ".signature code", "xsd:decimal"
    get project_entity_path("shop", ":TodaysSpecial")
    assert_select ".kind", "individual"

    # A property is also made from the top of its tree, and under another property.
    get project_entity_path("shop", "owl:topObjectProperty")
    assert_select ".toolbar button[popovertarget=dlg-child]", "Property"
    assert_select "#dlg-child input[name='op[action]'][value=add_object_property]"
    get project_entity_path("shop", ":hasTopping")
    assert_select ".toolbar button[popovertarget=dlg-child]", "Subproperty"
  end

  test "a class is made for a concept, and each shows the other" do
    get project_entity_path("shop", ":Food")
    assert_select ".toolbar button[popovertarget=dlg-class]", "Class"
    propose_and_apply(action: "add_class_for_concept", subject: "FoodItem", target: ":Food")
    get project_entity_path("shop", ":FoodItem")
    assert_equal %w[Food], rows("Concept")
    get project_entity_path("shop", ":Food")
    assert_equal %w[FoodItem], rows("Meaning of")
    assert_select group("Meaning of"), ".row-tools button[title=Remove]"

    # An existing class is linked from the concept's description.
    assert_select "#dlg-describe select[name='op[action]'] option[value=link_concept]"
    propose_and_apply(action: "link_concept", subject: ":Food", target: ":Pizza")
    get project_entity_path("shop", ":Pizza")
    assert_equal %w[Food], rows("Concept")
  end

  test "a constraint on the data of a class is set on its page, and what breaks it is listed" do
    get project_entity_path("shop", ":Pizza")
    assert_select "#dlg-constraint input[name='op[action]'][value=set_constraint]"
    assert_select "#dlg-constraint select[name='op[text]'] option", count: 4
    propose_and_apply(action: "add_individual", subject: "Bare", target: ":Margherita")
    propose_and_apply(action: "set_constraint", subject: ":Pizza", property: ":hasTopping", text: "1..*", range: ":CheeseTopping")
    get project_entity_path("shop", ":Pizza")
    assert_equal ["hasTopping 1..* CheeseTopping"], rows("Constraints")
    assert_select group("Constraints"), ".row-tools button[title=Remove]"

    # Bare is a Margherita, and so a Pizza: it needs a topping.
    get project_validation_path("shop")
    assert_select ".issue-group summary", /sh:minCount\s+Data that breaks sh:minCount\s+1/
    get project_entity_path("shop", ":Bare")
    assert_select ".issues li.error", /Bare hasTopping: at least 1 needed, 0 given/
  end

  test "the checks are listed for the project and on the concept they are about" do
    get project_validation_path("shop")
    assert_equal %w[1 0], css_select(".stat-n").map(&:text)
    assert_select "h1", "Checks"
    assert_select ".issue-group summary", /S14\s+More than one preferred label in a language\s+1/
    assert_select ".issue-group li a", "Soup"
    get project_entity_path("shop", ":Soup")
    assert_select ".issues li.error", /Soup has 2 preferred labels in en/
    get "/api/projects/shop/validation"
    assert_equal [["error", "S14", [":Soup"]]], response.parsed_body["issues"].map { |issue| issue.values_at("level", "rule", "terms") }
  end

  test "the taxonomy is downloaded as a workbook and imported from one" do
    get project_spreadsheet_path("shop", format: :xlsx)
    assert_equal Ontolin::Spreadsheet::MIME_TYPE, response.media_type
    workbook = File.join(@dir, "shop.xlsx")
    File.binwrite(workbook, response.body)
    assert_equal %w[id prefLabel@en broader inScheme topConceptOf], Roo::Excelx.new(workbook).sheet("Concepts").row(1)

    edited = File.join(@dir, "edited.xlsx")
    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: "Concepts") do |sheet|
      sheet.add_row(%w[id prefLabel@en broader])
      sheet.add_row([":Soup", "Soup", ":Food"])
      sheet.add_row([":Tea", "Tea", ":Drink"])
    end
    package.serialize(edited)
    post project_spreadsheet_path("shop"), params: { file: Rack::Test::UploadedFile.new(edited, Ontolin::Spreadsheet::MIME_TYPE) }
    assert_redirected_to project_validation_path("shop")
    follow_redirect!
    assert_select ".notice", "Imported 2 rows: 1 new term, 3 statements added, 2 removed."
    assert_equal %w[0 1], css_select(".stat-n").map(&:text) # Tea is in no scheme yet
    get project_entity_path("shop", ":Tea")
    assert_equal %w[Drink], rows("Broader")

    post project_spreadsheet_path("shop"), params: { file: fixture_file_upload("sample.ttl", "text/turtle") }
    assert_response :unprocessable_entity
    assert_select ".error", /not an Excel workbook/
  end
end
