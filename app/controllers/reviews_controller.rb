# What comes back from a request: an answer in the assistant's log, or ops planned against the ontology
# and shown in the page as a diff to approve. Nothing is saved here.
class ReviewsController < ApplicationController
  # From an edit dialog (one op), from a term dragged in a tree (a move), or from a plain-language request (the LLM proposes the ops).
  def create
    if params[:move]
      move = params.require(:move).permit(:term, :from, :to).to_h.symbolize_keys
      ops = Ontolin::Ops::Move.new(edit_project, **move).ops
      reply changes: changes_for(ops), summary: "Move #{move[:term]} to #{move[:to]}"
    elsif params[:op]
      op = params.require(:op).permit(*Ontolin::Ops::FIELDS).to_h
      op["text"] = op["subject"] if op["text"].blank? && %w[add_class add_concept add_scheme].include?(op["action"])
      reply changes: changes_for(one_per_line(op)), summary: params[:summary]
    else
      text = params[:text].to_s.strip
      raise Ontolin::Error, "describe the change first" if text.empty?
      begin
        result = Ontolin::LLM.propose(ontology_view.listing, text, model: llm_model, history: history)
      rescue Ontolin::Error => e
        return reply(text: text, error: e.message)
      end
      reply text: text, changes: changes_for(result["ops"]), summary: result["summary"], terms: known_terms(result["terms"])
    end
  end

  # Discards a proposal: takes it off the page, or its message out of the assistant's log.
  def destroy
    id = params[:reply].to_s[/\Areply-\h{12}\z/]
    render turbo_stream: id ? turbo_stream.remove(id) : turbo_stream.update("proposal", "")
  end

  # Properties a term has several values of: in the dialog, each line of the value is one of them.
  LISTED = %w[skos:altLabel skos:hiddenLabel].freeze

  private

  # The op as it is, or one op per line when it adds synonyms (a comma can be part of a label, a line break cannot).
  def one_per_line(op)
    return [op] unless op["action"] == "add_annotation" && LISTED.include?(op["property"])
    lines = op["text"].to_s.lines.map(&:strip).reject(&:empty?)
    lines.size > 1 ? lines.map { |line| op.merge("text" => line) } : [op]
  end

  # Earlier exchanges, as the browser kept them.
  def history
    JSON.parse(params[:history].presence || "[]")
  rescue JSON::ParserError
    []
  end

  # A proposal (changes to approve) is shown in the page, where a diff has room, until it is applied or discarded;
  # an answer goes to the assistant's log. What the reader wrote is kept in the log either way.
  # A reader who prefers so (Preferences) gets proposals in the log as well.
  def reply(text: nil, changes: [], summary: nil, terms: [], error: nil)
    in_page = changes.any? && proposals_in == "page"
    locals = { id: "reply-#{SecureRandom.hex(6)}", text: text, changes: changes, summary: summary, terms: terms, error: error, in_page: in_page }
    streams = [turbo_stream.update("error", "")]
    streams << turbo_stream.prepend(helpers.chat_log_id, partial: "reviews/message", locals: locals) if text.present? || !in_page
    streams << turbo_stream.update("proposal", partial: "reviews/review", locals: { changes: changes, summary: summary }) if in_page
    render turbo_stream: streams
  end
end
