# Ontolin

A browser-based editor for OWL and SKOS ontologies. Changes are described in plain language or made through small dialogs, shown as a diff, and saved only after you approve them.

```
docker compose up -d --build
open http://localhost:4567
```

## Tutorial

A small shop: customers, orders and a taxonomy of products.

**1. Create a project.** File → New project. A project is a folder, `data/shop/`, and its first ontology is `ontologies/shop.ttl`.

![New project](docs/tutorial/01-new-project.png)

**2. Add classes.** Open `owl:Thing` in the tree and press Subclass. Every change is shown as a diff first; Apply writes it to the file.

![New subclass](docs/tutorial/02-add-class.png)
![Proposed changes](docs/tutorial/03-review.png)

Add `Customer` and `Order` under `owl:Thing`, then `Corporation` and `Individual` under `Customer`.

**3. Add a property.** On `Customer`, press Property: `placesOrder`, an object property with the range `:Order`. On `Order`, add `orderDate`, a datatype property with the range `xsd:date`.

![New property](docs/tutorial/04-property.png)

**4. Describe a class.** In the Description panel of `Customer`, press Add and write a class expression in Manchester syntax.

![Equivalent to](docs/tutorial/05-describe.png)
![Description](docs/tutorial/06-description.png)

**5. Constrain the data.** On `Order`, press Constraint: `orderDate`, `1..1`, `xsd:date`. It is written as a SHACL shape.

![Constraint](docs/tutorial/07-constraint.png)

**6. Build a taxonomy.** On the project page, add a concept scheme (`ProductCategories`), then its top concepts (`Food`, `Drink`), then narrower concepts from each concept's page.

![Concept](docs/tutorial/08-concept.png)

**7. Check.** Tools → Check lists what breaks the SKOS integrity conditions and the SHACL shapes. Here an order has no date, and two concepts share a preferred label.

![Check](docs/tutorial/09-check.png)

**8. Ask in plain language.** With an API key set (see below), write in the Assistant box, e.g. `A corporation has a corporate number.` The proposal comes back as the same diff to approve.

**9. Exchange.** File → Excel gives the concepts as a workbook to edit and import again; File → Export gives the project as a zip, and each ontology can be exported as Turtle from the project page. Edit → Undo takes back the last change.

![Excel](docs/tutorial/10-excel.png)

## Files

Each project is a folder in `data/`. Every Turtle file in it is one ontology, read and written where it is, so a cloned repository opens as it is:

```
data/archimeo/
  ArchiMEO.ttl
  BPMN/BPMN.ttl
  EO/EO.ttl
```

What Ontolin adds goes to `ontologies/<last part of the ontology IRI>.ttl`; anything under `vendor/` is read-only; `catalog-v001.xml` maps each ontology IRI to its file, so Protégé and ROBOT open the same folder.

Class descriptions are edited in Manchester syntax (`hasTopping some CheeseTopping`). A taxonomy is kept in concept schemes, checked against the SKOS integrity conditions (Check), and exchanged with Excel (Excel: one row per concept). Data is checked against the SHACL shapes of the project (Check); a class page sets the usual constraints (`orderDate 1..1 xsd:date`).

A project is read as one graph, `owl:imports` is resolved inside it, and an edit is written to the file of the ontology the term belongs to.

Set `ANTHROPIC_API_KEY`, or `OPENAI_API_KEY` (with `OPENAI_BASE_URL` for any OpenAI-compatible server), in `.env` to enable plain-language edits.

The triples are kept in [Oxigraph](https://github.com/oxigraph/oxigraph), one named graph per file (`urn:ontolin:g:<project>/<path>`), and can be queried with SPARQL: in Ontolin with Tools → SPARQL (read-only, one project), or at `http://localhost:7878/query`. The Turtle files stay the source: the store is filled from them, and an edit is written back to its file. Without `OXIGRAPH_URL` the triples are kept in memory instead. `SPARQL_LOG=1` prints every query and update with its time (`docker compose logs -f app`).

Tests: `docker compose run --rm --no-deps -e RAILS_ENV=test app bin/rails test` (in memory; set `TEST_OXIGRAPH_URL` to run them on an Oxigraph server, which they empty)

Style: `docker compose run --rm --no-deps app bundle exec rubocop` (the rules are in `.rubocop.yml`)
