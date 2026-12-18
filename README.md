# Ontolin

A browser-based editor for OWL and SKOS ontologies. Changes are described in plain language or made through small dialogs, shown as a diff, and saved only after you approve them.

```
docker compose up -d --build
open http://localhost:4567
```

Each project is one Turtle file in `data/`. Set `ANTHROPIC_API_KEY`, or `OPENAI_API_KEY` (with `OPENAI_BASE_URL` for any OpenAI-compatible server), in `.env` to enable plain-language edits.

Tests: `docker compose run --rm -e RAILS_ENV=test app bin/rails test`
