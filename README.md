# Ontolin

A browser-based editor for OWL and SKOS ontologies. Changes are described in plain language or made through small dialogs, shown as a diff, and saved only after you approve them.

```
docker compose up -d --build
open http://localhost:4567
```

Each project is a folder in `data/`:

```
data/arch/
  ontologies/archimate.ttl   edited here; one file is one ontology, named after its IRI
  vendor/eo.ttl              borrowed, read-only
  catalog-v001.xml           written by Ontolin, so Protégé and ROBOT open the same folder
```

A project is read as one graph, `owl:imports` is resolved inside it, and an edit is written to the file of the ontology the term belongs to.

 Set `ANTHROPIC_API_KEY`, or `OPENAI_API_KEY` (with `OPENAI_BASE_URL` for any OpenAI-compatible server), in `.env` to enable plain-language edits.

Tests: `docker compose run --rm -e RAILS_ENV=test app bin/rails test`
