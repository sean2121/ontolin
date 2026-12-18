ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Tests run in one process: projects are cached in memory per process, and the suite takes about a second.
  end
end
