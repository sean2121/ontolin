# Positions for a drawing of one term and the terms around it:
# what it is a kind of above, its kinds below, what it points to on the right, what points to it on the left.
class NeighborGraph
  W = 960            # drawing width
  BOX_W = 168        # a term above or below
  BOX_H = 34
  GAP = 16
  PER_ROW = 4        # even, so the line down the middle runs between boxes
  MAX_ROWS = 2
  SIDE_W = 156       # a term on the left or right
  SIDE_MAX = 8
  STEP = 44          # distance between terms on a side
  LEAD = 142         # straight part of a link next to a side term; carries the property name
  SELF_DROP = 150    # farthest this term sits below the top of the side terms
  BUS = 18           # distance from a row to the line that joins it

  Box = Struct.new(:x, :y, :w, :h, :node, :more) do
    def cx
      x + w / 2.0
    end

    def cy
      y + h / 2.0
    end

    def bottom
      y + h
    end

    def right
      x + w
    end
  end
  Link = Struct.new(:box, :prop, :path, :label_x, :label_y)

  attr_reader :label, :self_box, :above, :below, :out, :incoming, :paths, :height

  # instance: the terms above are classes this term is an instance of (drawn dashed), not its superclasses.
  # full: draw every term below and beside this one instead of cutting long lists short with "+N more".
  def initialize(label, above:, below:, out:, incoming:, instance: false, full: false)
    @label = label
    @instance = instance
    @full = full
    @side_max = full ? [out.size, incoming.size, 1].max : SIDE_MAX
    @paths = []
    y = 6
    @above = rows(above, 1, y)
    y = @above.last.first.bottom + BUS * 2 + 10 if @above.any?
    sides = [[out.size, incoming.size].max, @side_max].min
    zone = [sides * STEP - (STEP - BOX_H), 46].max
    w = (label.length * 9.5 + 44).clamp(BOX_W, 320)
    # Centered between the side terms, but never so far down that a large graph opens with it out of view.
    @self_box = Box.new((W - w) / 2.0, y + [(zone - 46) / 2.0, SELF_DROP].min, w, 46)
    @out = side(out, y, zone, right: true)
    @incoming = side(incoming, y, zone, right: false)
    y += zone
    @below = rows(below, full ? below.size : MAX_ROWS, y + BUS * 2 + 10)
    y = @below.last.first.bottom if @below.any?
    @height = y + 6
    join_rows
  end

  def instance?
    @instance
  end

  def full?
    @full
  end

  private

  # Rows of boxes centered on the drawing; what does not fit becomes a "+N more" box.
  def rows(nodes, max_rows, top)
    cap = PER_ROW * max_rows
    items = nodes.size > cap ? nodes.first(cap - 1) + [nodes.size - cap + 1] : nodes
    items.each_slice(PER_ROW).each_with_index.map do |slice, r|
      left = (W - (slice.size * BOX_W + (slice.size - 1) * GAP)) / 2.0
      slice.each_with_index.map do |item, i|
        more = item if item.is_a?(Integer)
        Box.new(left + i * (BOX_W + GAP), top + r * (BOX_H + BUS + 10), BOX_W, BOX_H, more ? nil : item, more)
      end
    end
  end

  def side(rows, top, zone, right:)
    items = rows.size > @side_max ? rows.first(@side_max - 1) + [rows.size - @side_max + 1] : rows
    tall = items.size * STEP - (STEP - BOX_H)
    start = (self_box.cy - tall / 2.0).clamp(top, top + zone - tall) # beside this term, inside the zone
    items.each_with_index.map do |item, i|
      more = item if item.is_a?(Integer)
      box = Box.new(right ? W - SIDE_W : 0, start + i * STEP, SIDE_W, BOX_H, more ? nil : item[:node], more)
      # The property name sits above the straight part, clear of the arrowhead at the right-hand term.
      Link.new(box, more ? nil : item[:p], link_path(box, right), right ? box.x - LEAD - 8 : box.right + 8, box.cy - 22)
    end
  end

  # A link leaves the source's side and reaches the target's side; the arrowhead sits at the target.
  def link_path(box, right)
    s = self_box
    if right
      "M#{s.right},#{s.cy} C#{s.right + 70},#{s.cy} #{box.x - LEAD - 60},#{box.cy} #{box.x - LEAD},#{box.cy} L#{box.x - 7},#{box.cy}"
    else
      "M#{box.right},#{box.cy} L#{box.right + LEAD},#{box.cy} C#{box.right + LEAD + 60},#{box.cy} #{s.x - 70},#{s.cy} #{s.x - 7},#{s.cy}"
    end
  end

  # Hierarchy lines: one line from this term to a bar beside each row, and a short line from the bar to each box.
  def join_rows
    cx = W / 2.0
    if above.any?
      row = above.last
      bar = row.first.bottom + BUS + 5
      @paths << "M#{cx},#{self_box.y} L#{cx},#{bar}"
      @paths << "M#{[row.first.cx, cx].min},#{bar} L#{[row.last.cx, cx].max},#{bar}" if row.size > 1 || row.first.cx != cx
      @up_heads = row.map { |b| "M#{b.cx},#{bar} L#{b.cx},#{b.bottom + 9}" }
    end
    return if below.empty?
    bars = below.map { |row| row.first.y - BUS }
    @down_head = "M#{cx},#{bars.last} L#{cx},#{self_box.bottom + 9}"
    below.zip(bars).each do |row, bar|
      @paths << "M#{[row.first.cx, cx].min},#{bar} L#{[row.last.cx, cx].max},#{bar}"
      row.each { |b| @paths << "M#{b.cx},#{bar} L#{b.cx},#{b.y}" }
    end
  end

  public

  # Lines that end in the hollow "is a" arrowhead: one at each term above, one under this term for the terms below.
  def heads
    [*@up_heads, *@down_head]
  end
end
