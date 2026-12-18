FROM ruby:3.3-slim
RUN apt-get update && apt-get install -y --no-install-recommends build-essential libyaml-dev pkg-config && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY Gemfile Gemfile.lock ./
RUN bundle install
COPY . .
ENV RAILS_ENV=production DATA_DIR=/app/data RAILS_LOG_TO_STDOUT=1
RUN SECRET_KEY_BASE_DUMMY=1 bin/rails assets:precompile && chmod -R a+rwX tmp log storage
EXPOSE 4567
CMD ["bin/rails", "server", "-b", "0.0.0.0", "-p", "4567"]
