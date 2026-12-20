# Ontolin

A browser-based editor for OWL and SKOS ontologies. Changes are described in plain language or made through small dialogs, shown as a diff, and saved only after you approve them.

```
docker compose up -d --build
open http://localhost:4567
```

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

The triples are kept in [Oxigraph](https://github.com/oxigraph/oxigraph), one named graph per file (`urn:ontolin:g:<project>/<path>`), and can be queried with SPARQL at `http://localhost:7878/query`. The Turtle files stay the source: the store is filled from them, and an edit is written back to its file. Without `OXIGRAPH_URL` the triples are kept in memory instead. `SPARQL_LOG=1` prints every query and update with its time (`docker compose logs -f app`).

Tests: `docker compose run --rm --no-deps -e RAILS_ENV=test app bin/rails test` (in memory; set `TEST_OXIGRAPH_URL` to run them on an Oxigraph server, which they empty)

Style: `docker compose run --rm --no-deps app bundle exec rubocop` (the rules are in `.rubocop.yml`)
