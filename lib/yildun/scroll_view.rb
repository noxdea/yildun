# frozen_string_literal: true

module Yildun
  # A window over the scrollback and the screen. Rows are numbered from the start of the session,
  # so the view stays on its text while new output arrives and old rows leave the scrollback.
  class ScrollView
    MATCH = {background: 3, foreground: 0}.freeze
    CURRENT_MATCH = {background: 2, foreground: 0}.freeze
    private_constant :MATCH, :CURRENT_MATCH

    attr_reader :query

    def initialize(screen, height:)
      @screen, @height, @hits = screen, height, []
      @top = bottom_top
    end

    def height=(value)
      @height = value
      scroll(0)
    end

    def scroll(rows)
      @top = (@top + rows).clamp(first_row, bottom_top)
      self
    end

    def page(pages) = scroll(pages * [@height - 1, 1].max)
    def to_start = scroll(first_row - @top)
    def to_end = scroll(bottom_top - @top)

    # Selects the newest match at or above the bottom of the view. Lowercase queries ignore case.
    def search(query)
      @query = query
      @pattern = Regexp.new(Regexp.escape(query), query.match?(/[[:upper:]]/) ? nil : Regexp::IGNORECASE)
      base = first_row
      @hits = query.empty? ? [] : @screen.search(@pattern, regex: true).map { |match| base + match[:index] }
      @hit = @hits.rindex { |row| row < @top + @height } || (@hits.length - 1 if @hits.any?)
      show_hit
    end

    def older_match = move_hit(-1)
    def newer_match = move_hit(1)

    def rows
      (@top...(@top + @height)).map { |row| highlight(cells_at(row), row) }
    end

    def status
      position = "line #{@top - first_row + 1}/#{last_row - first_row}"
      return position if @query.nil? || @query.empty?
      return "#{position}  \"#{@query}\" not found" unless @hit

      "#{position}  \"#{@query}\" #{@hit + 1}/#{@hits.length}"
    end

    private

    def first_row = @screen.scrollback.total - @screen.scrollback.length
    def last_row = @screen.scrollback.total + @screen.cells.length
    def bottom_top = [last_row - @height, first_row].max

    def cells_at(row)
      history = @screen.scrollback
      return [] unless row.between?(first_row, last_row - 1)

      row < history.total ? history[row - first_row] : @screen.cells[row - history.total]
    end

    def move_hit(step)
      return self unless @hit

      gone = @hits.take_while { |row| row < first_row }.length
      @hits = @hits.drop(gone)
      @hit = @hits.empty? ? nil : ([@hit - gone, 0].max + step) % @hits.length
      show_hit
    end

    def show_hit
      return self unless @hit

      row = @hits[@hit]
      @top = row - @height / 2 unless row.between?(@top, @top + @height - 1)
      scroll(0)
    end

    def highlight(cells, row)
      return cells if @hits.empty? || !@hits.bsearch { |hit| hit >= row }.equal?(row)

      text = +""
      columns = cells.each_with_index.flat_map do |cell, column|
        text << cell.text
        [column] * cell.text.length
      end
      marked = {}
      text.scan(@pattern) { (Regexp.last_match.begin(0)...Regexp.last_match.end(0)).each { |index| marked[columns[index]] = true } }
      colors = row == @hits[@hit] ? CURRENT_MATCH : MATCH
      cells.each_with_index.map do |cell, column|
        marked[column] ? Tarazed::Cell.new(**cell.to_h, **colors) : cell
      end
    end
  end
end
