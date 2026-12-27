# frozen_string_literal: true

module Yildun
  # A window over the scrollback and the screen. Rows are numbered from the start of the session,
  # so the view stays on its text while new output arrives and old rows leave the scrollback.
  class ScrollView
    MATCH = {background: 3, foreground: 0}.freeze
    CURRENT_MATCH = {background: 2, foreground: 0}.freeze
    private_constant :MATCH, :CURRENT_MATCH

    attr_reader :query

    # commands returns the command records of the shell integration, whose rows are numbered the same way.
    def initialize(screen, height:, commands: -> { [] })
      @screen, @height, @commands, @hits = screen, height, commands, []
      @top = bottom_top
    end

    def height=(value)
      @height = value
      show(@top)
    end

    # Moves the view, or the end of the selection when there is one.
    def scroll(rows)
      @command = nil
      return show(@top + rows) unless @anchor

      @selected = (@selected + rows).clamp(first_row, last_row - 1)
      show(@top.clamp(@selected - @height + 1, @selected))
    end

    def page(pages) = scroll(pages * [@height - 1, 1].max)
    def to_start = scroll(first_row - last_row)
    def to_end = scroll(last_row - first_row)

    # Selects whole rows, starting with the current match or else the last row in view.
    def start_selection
      hit = @hits[@hit] if @hit
      @anchor = @selected = hit&.between?(@top, @top + @height - 1) ? hit : [@top + @height, last_row].min - 1
      self
    end

    def clear_selection = @anchor = @selected = nil
    def selecting? = !@anchor.nil?

    # Rows that the program's output wrapped are joined.
    def selected_text
      return "" unless selecting? && selected_rows.max >= first_row

      first, last = selected_rows.minmax.map { |row| [row - first_row, 0].max }
      @screen.selection([0, first], [@screen.columns, last], history: true)
    end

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

    # Moves to the prompt of the command before the current one, or before the top of the view.
    def older_command
      row = @command&.prompt_row || (@top == bottom_top ? last_row : @top)
      show_command(commands.reverse_each.find { |command| command.prompt_row < row })
    end

    def newer_command
      row = @command&.prompt_row || @top
      show_command(commands.find { |command| command.prompt_row > row })
    end

    # Selects what the current command wrote, or else the newest command that starts above the end of the view.
    def select_output
      command = @command || commands.reverse_each.find { |item| item.prompt_row < @top + @height } or return self
      # The last row is the one of the next prompt.
      first = [command.output_range.begin, command.prompt_row + 1, first_row].max
      last = command.output_range.end - 1
      return self if last < first

      @anchor, @selected, @command = first, last, command
      show(@top.clamp(@selected - @height + 1, @selected))
    end

    def rows
      marked = selecting? ? Range.new(*selected_rows.minmax) : []
      (@top...(@top + @height)).map do |row|
        cells = highlight(cells_at(row), row)
        marked.include?(row) ? cells.map { |cell| invert(cell) } : cells
      end
    end

    def status
      position = "line #{@top - first_row + 1}/#{last_row - first_row}"
      if @command
        failed = " (exit #{@command.exit_status})" unless @command.exit_status.zero?
        return "#{position}  $ #{@command.input.lines.first.to_s.chomp}#{failed}"
      end
      return position if @query.nil? || @query.empty?
      return "#{position}  \"#{@query}\" not found" unless @hit

      "#{position}  \"#{@query}\" #{@hit + 1}/#{@hits.length}"
    end

    private

    def first_row = @screen.scrollback.total - @screen.scrollback.length
    def last_row = @screen.scrollback.total + @screen.cells.length
    def bottom_top = [last_row - @height, first_row].max
    def selected_rows = [@anchor, @selected]

    def commands = @commands.call.select { |command| command.prompt_row >= first_row }

    def show_command(command)
      return self unless command

      @command = command
      @selected = command.prompt_row if selecting?
      show(command.prompt_row)
    end

    def show(row)
      @top = row.clamp(first_row, bottom_top)
      self
    end

    def invert(cell)
      Tarazed::Cell.new(**cell.to_h, attributes: cell.attributes.merge(inverse: !cell.attributes[:inverse]))
    end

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
      @command = nil
      return self unless @hit

      row = @hits[@hit]
      @selected = row if selecting?
      show(row.between?(@top, @top + @height - 1) ? @top : row - @height / 2)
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
