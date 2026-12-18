# One level of a sidebar tree: the roots of a tab, or the children of one node (loaded when it is opened).
class TreesController < ApplicationController
  def show
    @tab = Outline.tab(params[:id]) or raise Ontolin::Error, "unknown tab"
    if params[:parent]
      @nodes = outline.children(@tab[:key], params[:parent])
      @frame = params[:frame].to_s[/\Ak-\h{1,16}\z/] or raise Ontolin::Error, "invalid frame"
      @depth = params[:depth].to_i.clamp(1, 500)
    else
      @nodes = outline.roots(@tab[:key])
      @frame = "tree-#{@tab[:key]}"
      @depth = 0
    end
  end
end
