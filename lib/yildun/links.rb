# frozen_string_literal: true

module Yildun
  module Links
    module_function

    def at(screen, row, column, cwd: Dir.pwd)
      screen.links(row).find { |link| column.between?(link[:column], link[:end_column] - 1) } ||
        file_at(screen, row, column, cwd)
    end

    def file_at(screen, row, column, cwd)
      cells = screen.cells.fetch(row)
      offset = cells.first(column + 1).sum { |cell| cell.text.length } - 1
      cells.map(&:text).join.to_enum(:scan, /([^\s:"'()]+):(\d+)(?::\d+)?/).each do
        match = Regexp.last_match
        next unless offset.between?(match.begin(0), match.end(0) - 1)

        path = File.expand_path(match[1], cwd)
        return screen.file_paths(row, cwd: cwd).find { |link| link[:path] == path && link[:line] == match[2].to_i }
      end
      nil
    end
    private_class_method :file_at

    def open(url, opener: nil)
      raise ArgumentError, "only http(s) and mailto links are allowed" unless url.to_s.match?(/\A(?:https?|mailto):/i)
      return opener.call(url) if opener
      command = RUBY_PLATFORM.match?(/darwin/) ? "open" : "xdg-open"
      Process.spawn(command, url.to_s, out: File::NULL, err: File::NULL).tap { |pid| Process.detach(pid) }
    end
  end
end
