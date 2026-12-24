require "yaml"
require "markd"
require "uri"

module Sage
  class Config
    getter title : String
    getter base_url : String
    # The path of `base_url`, with a slash at both ends.
    getter base_path : String
    # Theme names, highest priority first. Each lives in themes/<name>/.
    getter themes : Array(String)
    getter themes_dir : String
    getter permalinks : Hash(String, String)
    getter cascade : FrontMatter::Data
    # Highlighting theme name, nil when highlighting is off.
    getter highlight_theme : String?
    # Theme used under `prefers-color-scheme: dark`, nil for none.
    getter highlight_dark_theme : String?
    getter? line_numbers : Bool
    # nested | expanded | compact | compressed
    getter sass_style : String
    getter taxonomies : Array(String)
    getter content_dir : String
    getter layouts_dir : String
    getter static_dir : String
    getter data_dir : String
    getter paginate : Int32
    getter markdown : Markd::Options
    getter output_dir : String
    getter params : FrontMatter::Data
    getter root : String

    DEFAULT_TAXONOMIES = ["tags", "categories"]

    def initialize(@root : String, data : FrontMatter::Data = FrontMatter::Data.new) # ameba:disable Metrics/CyclomaticComplexity
      @title = Values.text?(data["title"]?) || ""
      @base_url = normalize_base_url(data["base_url"]?.try(&.as_s?) || "/")
      @base_path = path_of(@base_url)
      @permalinks = data["permalinks"]?.try(&.as_h?).try(&.to_h { |k, v| {k.to_s, v.raw.to_s} }) || {} of String => String
      @cascade = data["cascade"]?.try(&.as_h?).try(&.to_h { |k, v| {k.to_s, v} }) || FrontMatter::Data.new
      @highlight_theme = "default-dark"
      @highlight_dark_theme = nil
      @line_numbers = false
      @taxonomies = data["taxonomies"]?.try(&.as_a?).try(&.map(&.raw.to_s)) || DEFAULT_TAXONOMIES
      @content_dir = File.join(@root, data["content_dir"]?.try(&.as_s?) || "content")
      @layouts_dir = File.join(@root, data["layouts_dir"]?.try(&.as_s?) || "layouts")
      @static_dir = File.join(@root, data["static_dir"]?.try(&.as_s?) || "static")
      @data_dir = File.join(@root, data["data_dir"]?.try(&.as_s?) || "data")
      @paginate = data["paginate"]?.try(&.as_i?) || 0
      @markdown = markdown_options(data["markdown"]?)
      @sass_style = data["sass"]?.try(&.as_h?).try(&.[YAML::Any.new("style")]?).try(&.as_s?) || "nested"
      @output_dir = File.expand_path(data["output_dir"]?.try(&.as_s?) || "public", @root)
      @themes_dir = File.join(@root, data["themes_dir"]?.try(&.as_s?) || "themes")
      @themes = case t = data["theme"]?.try(&.raw)
                when String then [t]
                when Array  then t.map(&.raw.to_s)
                else             [] of String
                end
      @themes.each do |name|
        dir = File.join(@themes_dir, name)
        raise Error.new("theme not found: #{dir}") unless Dir.exists?(dir)
      end
      @params = data["params"]?.try(&.as_h?).try { |h| h.transform_keys(&.to_s) } || FrontMatter::Data.new
    end

    # Directories to search, highest priority first: the site's own, then
    # each theme's, in the order themes are listed.
    def layout_dirs : Array(String)
      [@layouts_dir] + @themes.map { |t| File.join(@themes_dir, t, "layouts") }
    end

    def static_dirs : Array(String)
      [@static_dir] + @themes.map { |t| File.join(@themes_dir, t, "static") }
    end

    def data_dirs : Array(String)
      [@data_dir] + @themes.map { |t| File.join(@themes_dir, t, "data") }
    end

    def self.load(root : String, file : String = "config.yml") : Config
      path = File.join(root, file)
      data = FrontMatter::Data.new
      if File.exists?(path)
        parsed = YAML.parse(File.read(path))
        if hash = parsed.as_h?
          hash.each { |k, v| data[k.to_s] = v }
        elsif !parsed.raw.nil?
          raise Error.new("#{file}: must be a mapping")
        end
      end
      new(root, data)
    rescue e : YAML::ParseException
      raise Error.new("#{file}: #{e.message}", cause: e)
    end

    def base_url=(url : String)
      @base_url = normalize_base_url(url)
      @base_path = path_of(@base_url)
    end

    # `markdown:` block: boolean markd options by name, plus `highlight`
    # (false, or a theme name), `highlight_dark` (a theme name) and
    # `line_numbers`.
    private def markdown_options(any : YAML::Any?) : Markd::Options # ameba:disable Metrics/CyclomaticComplexity
      o = Markd::Options.new
      any.try(&.as_h?).try &.each do |k, v|
        flag = v.as_bool? || false
        case k.to_s
        when "highlight"
          @highlight_theme = v.as_s? || (flag ? "default-dark" : nil)
          next
        when "highlight_dark"
          @highlight_dark_theme = v.as_s?
          next
        when "line_numbers"
          @line_numbers = flag
          next
        when "gfm"         then o.gfm = flag
        when "smart"       then o.smart = flag
        when "safe"        then o.safe = flag
        when "source_pos"  then o.source_pos = flag
        when "prettyprint" then o.prettyprint = flag
        when "emoji"       then o.emoji = flag
        when "tagfilter"   then o.tagfilter = flag
        when "autolink"    then o.autolink = flag
        else                    raise Error.new("config: unknown markdown option #{k}")
        end
      end
      o
    end

    private def normalize_base_url(url : String) : String
      url.ends_with?('/') ? url : url + "/"
    end

    # Goes into html, css and scripts as it is, so what could end a string
    # there is encoded.
    private def path_of(base_url : String) : String
      path = URI.parse(base_url).path
      parts = path.starts_with?('/') ? path.split('/', remove_empty: true) : [] of String
      return "/" if parts.empty?
      "/#{parts.join('/')}/".gsub(/[^A-Za-z0-9_.~!$*+,;=:@%\/-]/) { |c| URI.encode_path(c) }
    rescue e : URI::Error
      raise Error.new("base_url #{base_url}: #{e.message}", cause: e)
    end
  end
end
