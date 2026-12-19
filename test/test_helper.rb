ENV["RAILS_ENV"] ||= "test"
# Tests empty the store they run on: never the one the app uses. Without TEST_OXIGRAPH_URL they keep the triples in memory.
ENV["OXIGRAPH_URL"] = ENV["TEST_OXIGRAPH_URL"].to_s
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Tests run in one process: projects are cached in memory per process, and the suite takes about a second.
  end
end
