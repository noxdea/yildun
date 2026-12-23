# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class SettingsTest < Minitest::Test
  def test_jsonc_layers_merge_without_replacing_nested_defaults
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, <<~JSONC)
        {
          // comments are accepted
          "theme": "default",
          "font": {"size": 16,},
        }
      JSONC
      settings = Yildun::Settings.load(path)
      assert_equal "default", settings["theme"]
      assert_equal 16, settings["font"]["size"]
      assert_equal true, settings["font"]["ligatures"]
    end
  end

  def test_invalid_jsonc_is_reported
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, "{bad")
      assert_raises(ArgumentError) { Yildun::Settings.load(path) }
    end
  end

  def test_settings_must_be_an_object_and_may_start_with_a_byte_order_mark
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, "[1]")
      assert_raises(ArgumentError) { Yildun::Settings.load(path) }
      File.binwrite(path, "\xEF\xBB\xBF{\"theme\": \"default\"}")
      assert_equal "default", Yildun::Settings.load(path)["theme"]
    end
  end

  def test_session_state_ignores_documents_of_another_shape
    Dir.mktmpdir do |directory|
      path = File.join(directory, "session.json")
      ["[]", "{}", '{"tabs": 1}', "null", "{"].each do |content|
        File.write(path, content)
        assert_equal [], Yildun::SessionState.load(path), content
      end
    end
  end

  def test_comments_inside_strings_are_preserved
    settings = Yildun::Settings.new("url" => "https://example.test/a//b")
    assert_equal "https://example.test/a//b", settings["url"]

    parsed = Yildun::Settings.parse_jsonc('{"url":"https://example.test/a//b",}')
    assert_equal "https://example.test/a//b", parsed.fetch("url")
  end
end
