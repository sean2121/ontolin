require "test_helper"
require "tmpdir"

class PagesTest < ActionDispatch::IntegrationTest
  setup do
    Ontolin.store.reset!
    @dir = Dir.mktmpdir
    FileUtils.cp(file_fixture("sample.ttl"), File.join(@dir, "sample.ttl"))
    @configured_dir = Rails.configuration.x.data_dir
    Rails.configuration.x.data_dir = @dir
  end

  teardown do
    Ontolin::Project.list(@dir).each { |name| Ontolin::Project.open(@dir, name).flush } # let background writes finish
    Rails.configuration.x.data_dir = @configured_dir
    FileUtils.rm_rf(@dir)
  end

  test "the root opens the first project" do
    get root_path
    assert_redirected_to project_path("sample")
  end

  test "without projects the root offers to create one" do
    get root_path # loose files become project folders
    FileUtils.rm_rf(File.join(@dir, "sample"))
    get root_path
    assert_select "h1", "No project yet"
  end

  test "the overview counts entities by kind" do
    get project_path("sample")
    assert_select "h1", "sample"
    assert_equal %w[3 2 2 0], css_select(".stat-n").map(&:text)
    assert_select ".tab", text: /Classes\s*3/
  end

  test "terms that point at a class are listed in full under its description" do
    get project_entity_path("sample", ":Customer")
    assert_select "details.group summary", /Referenced by \(placedBy\)\s*1/
    assert_select "details.group li a", "Order"
  end

  test "annotations are edited from their own rows" do
    get project_entity_path("sample", ":Party")
    assert_select ".toolbar button", text: "Label", count: 0
    assert_select ".panel h2 button[popovertarget=dlg-annotation]", "Add"
    assert_select ".row-tools button[popovertarget=dlg-annotation-1][title=Edit]"
    assert_select ".row-tools button[title=Remove]"
    assert_select "#dlg-annotation-1 input[name='op[old_text]'][value=Party]"
    assert_select "#dlg-annotation-1 input[name='op[property]'][value='rdfs:label']"
    assert_select "#dlg-annotation select[name='op[property]'] option[selected]", "rdfs:label"
    post project_review_path("sample"), params: { op: { action: "replace_annotation", subject: ":Party", property: "rdfs:label", old_text: "Party", old_lang: "en", text: "Actor", lang: "en" } }, as: :turbo_stream
    assert_select ".diff .rem", /rdfs:label "Party"@en/
    assert_select ".diff .add", /rdfs:label "Actor"@en/
  end

  test "an entity page shows its place in the hierarchy" do
    get project_entity_path("sample", ":Customer")
    assert_select "h1", "Customer"
    assert_equal %w[owl:Thing Party], css_select(".crumbs a").map(&:text)
    assert_select ".graph a.node", "Party"
    # A plain page load leaves the tree collapsed; navigation inside the page opens it.
    assert_select "[data-outline-target=here]:not([data-reveal])"
    get project_entity_path("sample", ":Customer"), headers: { "Turbo-Frame" => "main" }
    assert_select "[data-outline-target=here][data-reveal]"
  end

  test "a term is drawn with the terms around it" do
    File.write(File.join(@dir, "menu.ttl"), <<~TTL)
      @prefix : <http://ex.org/m#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :Pizza a owl:Class . :Topping a owl:Class . :Tomato a owl:Class ; rdfs:subClassOf :Topping . :Cheese a owl:Class ; rdfs:subClassOf :Topping .
      :hasTopping a owl:ObjectProperty .
      :Margherita a owl:Class ; rdfs:subClassOf :Pizza ,
        [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:someValuesFrom :Tomato ] ,
        [ a owl:Restriction ; owl:onProperty :hasTopping ; owl:allValuesFrom [ a owl:Class ; owl:unionOf ( :Tomato :Cheese ) ] ] .
      :Italy a owl:NamedIndividual , :Country . :Country a owl:Class .
    TTL
    get project_entity_path("menu", ":Margherita")
    assert_equal %w[Cheese Tomato Pizza Margherita], css_select(".graph .gl").map { |n| n.text.strip }
    assert_equal %w[hasTopping hasTopping], css_select(".graph .prop").map(&:text)
    get project_entity_path("menu", ":Tomato")
    assert_equal %w[Margherita Topping Tomato], css_select(".graph .gl").map { |n| n.text.strip } # Margherita points here
    get project_entity_path("menu", ":Italy")
    assert_select ".graph .instance"
    assert_equal %w[Country Italy], css_select(".graph .gl").map { |n| n.text.strip }
  end

  test "a SKOS vocabulary opens on its concepts" do
    File.write(File.join(@dir, "terms.ttl"), <<~TTL)
      @prefix : <http://ex.org/t#> . @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
      :Revenue a skos:Concept ; skos:prefLabel "Revenue"@en .
      :NetRevenue a skos:Concept ; skos:prefLabel "Net revenue"@en ; skos:broader :Revenue .
    TTL
    get project_path("terms")
    assert_select ".tab:has(input[checked])", text: /Concepts\s*2/
    get project_entity_path("terms", ":Revenue")
    assert_select ".group", text: /Narrower\s*1\s*NetRevenue/
    get project_entity_path("terms", ":NetRevenue")
    assert_select ".group", text: /Broader\s*1\s*Revenue/
  end

  test "labels are shown when the reader asks for them" do
    patch display_project_path("sample"), params: { mode: "label" }
    get project_entity_path("sample", ":placedBy")
    assert_select "h1", "placed by"
  end

  test "the reader chooses which annotation properties labels come from, in order" do
    File.write(File.join(@dir, "o.ttl"), <<~TTL)
      @prefix : <http://ex.org/o#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
      :Both a owl:Class ; skos:prefLabel "Preferred"@en ; rdfs:label "Plain"@en .
    TTL
    patch display_project_path("o"), params: { mode: "label" }
    get project_entity_path("o", ":Both")
    assert_select "h1", "Preferred"
    assert_select "#dlg-preferences select[name='props[0]'] option[selected]", "skos:prefLabel"
    assert_equal %w[Display Assistant Appearance], css_select("#dlg-preferences .prefs-tab").map { |tab| tab.text.strip }
    assert_select "#dlg-preferences .prefs[data-section]", 4
    patch display_project_path("o"), params: { mode: "label", props: { "0" => "rdfs:label", "1" => "skos:prefLabel", "2" => "" } }
    get project_entity_path("o", ":Both")
    assert_select "h1", "Plain"
    assert_select "#dlg-preferences input[name='mode'][value='label'][checked]"
    assert_select "#dlg-preferences select[name='props[0]'] option[selected]", "rdfs:label"
  end

  test "a long list in the graph opens in full from its more box" do
    File.write(File.join(@dir, "many.ttl"), <<~TTL)
      @prefix : <http://ex.org/many#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      :Named a owl:Class .
      #{(1..12).map { |i| ":P#{i} a owl:Class ; rdfs:subClassOf :Named ." }.join("\n")}
    TTL
    get project_entity_path("many", ":Named")
    assert_select ".graph a.gl.node", 8 # owl:Thing above, seven of the twelve below
    assert_select ".graph.large", 0
    assert_select ".graph a.gl.more[href=?]", project_entity_path("many", ":Named", graph: "all"), text: "+5 more"
    get project_entity_path("many", ":Named", graph: "all")
    assert_select ".graph.large a.gl.node", 13
    assert_select ".graph .gl.more", 0
  end

  test "a project shows its ontologies; borrowed terms are read-only" do
    FileUtils.mkdir_p([File.join(@dir, "zoo", "ontologies"), File.join(@dir, "zoo", "vendor")])
    File.write(File.join(@dir, "zoo", "vendor", "base.ttl"), <<~TTL)
      @prefix : <http://ex.org/base#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
      <http://ex.org/base> a owl:Ontology .
      :Animal a owl:Class ; rdfs:label "Animal"@en .
    TTL
    File.write(File.join(@dir, "zoo", "ontologies", "zoo.ttl"), <<~TTL)
      @prefix : <http://ex.org/zoo#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
      <http://ex.org/zoo> a owl:Ontology ; owl:imports <http://ex.org/base> , <http://ex.org/elsewhere> .
      :Keeper a owl:Class .
    TTL
    get project_path("zoo")
    assert_select ".include-list .chip", "ontologies/zoo.ttl"
    assert_select ".include-list .chip.ghost", "vendor/base.ttl"
    assert_select ".include-list li", /not here.*elsewhere/m
    assert_select "#dlg-import select option[value=vendor]"

    get project_tree_path("zoo", "classes")
    assert_select "a.name.included", "base:Animal"
    assert_select "a.name:not(.included)", "Keeper"
    get project_entity_path("zoo", "base:Animal")
    assert_select ".note code", "vendor/base.ttl"
    assert_select "#dlg-rename", 0
    assert_select "#dlg-annotation", 0
    assert_select "#dlg-child" # a subclass of a borrowed class is this project's own
    post project_review_path("zoo"), params: { op: { action: "set_label", subject: "base:Animal", text: "Beast", lang: "en" } }, as: :turbo_stream
    assert_select ".warn", /vendor\/base.ttl, which is read-only/

    # Working in one file: only its terms are listed.
    patch work_in_project_path("zoo"), params: { ontology: "base" }
    follow_redirect!
    assert_select "#scope option[selected]", "vendor/base.ttl"
    assert_select ".stat-n", "1"
    get project_tree_path("zoo", "classes")
    assert_select "a.name", "base:Animal"
    assert_select "a.name", text: "Keeper", count: 0
    patch work_in_project_path("zoo"), params: { ontology: "" }
    get project_tree_path("zoo", "classes")
    assert_select "a.name", "Keeper"
    get project_entity_path("zoo", ":Keeper")
    assert_select "#dlg-rename"
  end

  test "the reader chooses the language model" do
    get project_path("sample")
    default = Ontolin::LLM.model
    assert_select ".chat .hint", /#{Regexp.escape(default)}/
    assert_select "#pref-model option[selected]", default
    patch display_project_path("sample"), params: { mode: "name", model: "some-model-2" }
    get project_path("sample")
    assert_select ".chat .hint", /some-model-2/
    assert_select "#pref-model option[selected]", "some-model-2"
    patch display_project_path("sample"), params: { mode: "name", model: "not a model id" }
    get project_path("sample")
    assert_select ".chat .hint", /#{Regexp.escape(default)}/
  end

  test "the theme is chosen in preferences" do
    get project_path("sample")
    assert_select "body[data-theme]", 0
    patch display_project_path("sample"), params: { mode: "name", theme: "light" }
    get project_path("sample")
    assert_select "body[data-theme=light]"
    assert_select "#pref-theme-light[checked]"
    patch display_project_path("sample"), params: { mode: "name", theme: "" }
    get project_path("sample")
    assert_select "body[data-theme]", 0
  end

  test "a question is answered with links to the terms it is about" do
    reply = { "summary" => "It is :Customer, placed through :placedBy (not nope:X). See <http://example.org/sample#Order> too.",
              "ops" => [], "terms" => [":Customer", ":Missing", "nope:X", ":Customer"] }
    original = Ontolin::LLM.method(:propose)
    heard = nil
    Ontolin::LLM.define_singleton_method(:propose) { |*, **options| heard = options[:history]; reply }
    begin
      post project_review_path("sample"), params: { text: "Which class is the customer?", history: [{ user: "hi", assistant: "{}" }].to_json }, as: :turbo_stream
    ensure
      Ontolin::LLM.define_singleton_method(:propose, original)
    end
    assert_select "turbo-stream[action=prepend][target=chat-log-sample] .msg-user", "Which class is the customer?"
    assert_equal [{ "user" => "hi", "assistant" => "{}" }], heard # what was said before goes to the model
    assert_select ".msg[data-user=?]", "Which class is the customer?"
    assert_equal reply["summary"], JSON.parse(css_select(".msg").first["data-assistant"])["summary"]
    assert_select ".review-head p a[href=?]", project_entity_path("sample", ":Customer"), text: "Customer"
    assert_select ".review-head p a[href=?]", project_entity_path("sample", ":placedBy")
    assert_select ".review-head p", /not nope:X/
    assert_select ".review-head p a[href=?]", project_entity_path("sample", ":Order") # named by its IRI in angle brackets
    assert_select ".answer-terms a.chip", 1
    assert_select "button", text: "Apply selected", count: 0
  end

  test "an unknown prefix is reported on the page" do
    get project_entity_path("sample", "nope:X")
    assert_response :not_found
    assert_select "h1", "Term not found"
  end

  test "terms without a declared prefix are addressed by their full IRI" do
    File.write(File.join(@dir, "ext.ttl"), "@prefix owl: <http://www.w3.org/2002/07/owl#> . <http://ex.org/a/b#Thing.v2> a owl:Class .")
    get project_tree_path("ext", "classes"), headers: { "Turbo-Frame" => "tree-classes" }
    link = css_select(".row .name").last
    assert_equal "Thing.v2", link.text
    get link["href"]
    assert_select "h1", "Thing.v2"
    assert_select ".iri", "http://ex.org/a/b#Thing.v2"
  end

  test "a tree loads one level at a time" do
    get project_tree_path("sample", "classes"), headers: { "Turbo-Frame" => "tree-classes" }
    assert_equal ["owl:Thing", "Order", "Party"], css_select(".row .name").map(&:text)
    frame = css_select("turbo-frame[src]").first
    get frame["src"], headers: { "Turbo-Frame" => frame["id"] }
    assert_select "turbo-frame##{frame['id']} .row .name", "Customer"
  end

  test "a row of the class and concept trees offers a new term under it" do
    get project_path("sample")
    assert_select "#dlg-tree-add input[name='op[target]']"
    get project_tree_path("sample", "classes"), headers: { "Turbo-Frame" => "tree-classes" }
    assert_select ".row[data-id=':Party'] .row-add[data-outline-op-param=add_class][data-outline-under-param=':Party']"
    assert_select ".row[data-id=':Party'] .row-add[title=?]", "New subclass of Party"
    get project_tree_path("sample", "object_properties"), headers: { "Turbo-Frame" => "tree-object_properties" }
    assert_select ".row-add", 0
    assert_select ".tree-add", 0
    get project_tree_path("sample", "concepts"), headers: { "Turbo-Frame" => "tree-concepts" }
    assert_select ".tree-add[data-outline-op-param=add_scheme]", "+ New concept scheme"
  end

  test "a field that names a term is completed from the search" do
    get project_entity_path("sample", ":Revenue")
    assert_select "#dlg-describe input[name='op[target]'][data-controller=complete][data-complete-kinds-value=?]", EntityPage::LINKED_FROM_CONCEPT.to_json
    assert_select "#dlg-describe input[data-complete-url-value=?]", project_search_path("sample", format: :json)
    get project_search_path("sample", format: :json, q: "net")
    hit = response.parsed_body.find { |term| term["id"] == ":NetRevenue" }
    assert_equal({ "id" => ":NetRevenue", "label" => "Net revenue", "kinds" => ["concept"] }, hit)
  end

  test "the top bar has the menus of an editor" do
    get project_path("sample")
    assert_equal %w[File Edit View Tools], css_select(".menubar summary").map { |summary| summary.text.strip }
    assert_select ".menu-items form[action=?] button", undo_project_changes_path("sample"), "Undo"
    assert_select ".menu-items form[action=?] button", redo_project_changes_path("sample"), "Redo"
    assert_select ".menu-items .menu-item.checked", "Show names"
    assert_select ".menu-items [popovertarget=dlg-preferences]"
  end

  test "search lists matching terms" do
    get project_search_path("sample", q: "revenue")
    assert_equal ["Revenue", "NetRevenue"].sort, css_select("#hits .row .name").map(&:text).sort
  end

  test "a proposal is shown in the page, and a typed request leaves a note in the log" do
    get project_path("sample")
    assert_select ".page > #proposal"
    post project_review_path("sample"), params: { op: { action: "add_class", subject: "Supplier", target: ":Party" } }
    assert_select "turbo-stream[action=update][target=proposal] .diff .add", /:Supplier rdfs:subClassOf :Party/
    assert_select "turbo-stream[action=update][target=proposal] .change-file", "ontologies/sample.ttl"
    assert_select "turbo-stream[target=chat-log-sample]", 0

    reply = { "summary" => "Adds a supplier.", "ops" => [{ "action" => "add_class", "subject" => "Supplier", "target" => ":Party" }], "terms" => [] }
    original = Ontolin::LLM.method(:propose)
    Ontolin::LLM.define_singleton_method(:propose) { |*, **| reply }
    begin
      post project_review_path("sample"), params: { text: "Add suppliers" }, as: :turbo_stream
    ensure
      Ontolin::LLM.define_singleton_method(:propose, original)
    end
    assert_select "turbo-stream[target=chat-log-sample] .msg-note", /Adds a supplier.*1 change, shown in the page/m
    assert_select "turbo-stream[target=chat-log-sample] .diff", 0
    assert_select "turbo-stream[target=proposal] input[name='ops[]']", 1

    delete project_review_path("sample"), as: :turbo_stream
    assert_select "turbo-stream[action=update][target=proposal]"
    assert_select "turbo-stream[target=proposal] .review", 0

    # The reader may have proposals in the assistant's pane instead.
    patch display_project_path("sample"), params: { proposals: "chat" }
    post project_review_path("sample"), params: { op: { action: "add_class", subject: "Supplier", target: ":Party" } }
    assert_select "turbo-stream[target=proposal]", 0
    assert_select "turbo-stream[action=prepend][target=chat-log-sample] .msg .diff .add"
    reply_id = css_select(".msg").first["id"]
    assert_select ".msg input[name=reply][value=?]", reply_id
    delete project_review_path("sample"), params: { reply: reply_id }, as: :turbo_stream
    assert_select "turbo-stream[action=remove][target=?]", reply_id
  end

  test "an edit is previewed as a diff, applied on approval, and can be undone" do
    post project_review_path("sample"), params: { op: { action: "add_class", subject: "Supplier", target: ":Party", lang: "en" } }
    assert_equal Mime[:turbo_stream], response.media_type
    assert_select ".diff .add", text: /:Supplier rdfs:subClassOf :Party/
    op = css_select("input[name='ops[]']").first["value"]

    post project_changes_path("sample"), params: { ops: [op] }, headers: { "Referer" => project_entity_url("sample", ":Party") }
    assert_redirected_to project_entity_path("sample", ":Supplier")
    follow_redirect!
    assert_select "h1", "Supplier"
    assert_select "[data-outline-target=here][data-reveal]"

    post undo_project_changes_path("sample"), headers: { "Referer" => project_entity_url("sample", ":Supplier") }
    assert_redirected_to project_path("sample") # the term it was showing no longer exists
    get project_path("sample")
    assert_select ".tab", text: /Classes\s*3/

    post redo_project_changes_path("sample"), headers: { "Referer" => project_url("sample") }
    get project_entity_path("sample", ":Supplier")
    assert_select "h1", "Supplier"
    post redo_project_changes_path("sample"), as: :turbo_stream
    assert_response :unprocessable_entity
    assert_match(/nothing to redo/, response.body)
  end

  test "applying nothing is refused" do
    post project_changes_path("sample")
    assert_response :unprocessable_entity
    assert_select ".error", /select at least one change/
  end

  test "a project can be created, imported into and exported" do
    post projects_path, params: { name: "fresh" }
    assert_redirected_to project_path("fresh")
    post import_project_path("fresh"), params: { file: fixture_file_upload("sample.ttl", "text/turtle") }
    assert_redirected_to project_path("fresh")
    get export_project_path("fresh", format: :ttl)
    assert_equal "text/turtle", response.media_type
    assert_includes response.body, ":Customer"
    assert File.exist?(File.join(@dir, "fresh", "ontologies", "sample.ttl"))
    get "/api/projects/fresh/ontologies"
    assert_equal [{ "name" => "sample", "file" => "ontologies/sample.ttl", "readonly" => false, "main" => true }],
                 response.parsed_body["ontologies"].map { |o| o.slice("name", "file", "readonly", "main") }
  end

  test "the JSON API serves the same trees and edits" do
    get "/api/projects/sample/tree"
    tree = response.parsed_body
    assert_equal ["owl:Thing"], tree["classes"].map { |n| n["id"] }
    assert_equal ["owl:topObjectProperty"], tree["object_properties"].map { |n| n["id"] }

    post "/api/projects/sample/apply", params: { ops: [{ action: "set_label", subject: "Order", text: "注文", lang: "ja" }] }, as: :json
    assert_equal ["set_label"], response.parsed_body["changes"].map { |c| c["op"]["action"] }
    get "/api/projects/sample/entity", params: { id: ":Order", render: "label", lang: "ja" }
    assert_equal "注文", response.parsed_body["label"]

    # Form posts (what another site could send from the browser) are refused.
    post "/api/projects/sample/undo", params: { x: 1 }
    assert_response :unsupported_media_type
  end

  test "a SPARQL query is answered as a table whose terms link to their pages" do
    get project_query_path("sample", q: "SELECT ?c WHERE { ?c rdfs:subClassOf :Party }")
    assert_select ".answer-table th", "?c"
    assert_select ".answer-table td a", "Customer"
  end

  test "a query that cannot be read says why" do
    get project_query_path("sample", q: "SELEC ?c")
    assert_select ".warn", /SPARQL/
  end
end
