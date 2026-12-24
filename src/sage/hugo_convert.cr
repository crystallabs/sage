module Sage
  # One-time translation of Hugo shortcode calls into Jinja macro calls.
  #
  #   {{< L "https://x" "text" >}}      -> {{ L("https://x", "text") }}
  #   {{< fig src="a.png" >}}           -> {{ fig(src="a.png") }}
  #   {{< bq cite="me" >}}text{{< /bq >}} -> {% call bq(cite="me") %}text{% endcall %}
  #
  # Both `{{<` and `{{%` are accepted, and calls may be nested or span lines.
  # Dashes in names become underscores. What Jinja would trip over is wrapped
  # in `{% raw %}`: heading ids, as in `## Title {#id}`, and Hugo's notation
  # for showing a call instead of making it, `{{</* L "x" */>}}`. Front matter
  # and what is in `{% raw %}` already are left untouched.
  module HugoConvert
    RAW     = /\{% raw %\}.*?\{% endraw %\}/m
    ID      = /\{#[A-Za-z][\w:.-]*\}/
    ESCAPED = /\{\{([<%])\/\*(.*?)\*\/([>%])\}\}/m
    TAG     = /\{\{[<%]\s*(\/?)([A-Za-z_][\w-]*)\s*(.*?)\s*[>%]\}\}/m
    ANY     = Regex.union(RAW, ID, ESCAPED, TAG)
    CALL    = Regex.union(RAW, TAG)
    ARG     = /\G\s*(?:([A-Za-z_][\w-]*)=)?(?:"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)'|`([^`]*)`|([^\s"'`]+))/

    # *paired* is set on both halves of a `{{< x >}}...{{< /x >}}` pair.
    class Tag
      getter name : String
      getter args : String
      getter range : Range(Int32, Int32)
      getter? closing : Bool
      property? paired = false

      def initialize(@name, @args, @closing, @range)
      end
    end

    def self.convert(source : String) : String
      if bounds = FrontMatter.locate(source)
        return source.byte_slice(0, bounds[2]) + convert_body(source.byte_slice(bounds[2]))
      end
      convert_body(source)
    end

    private def self.convert_body(source : String) : String
      source = source.gsub(ANY) do |text|
        case text
        when RAW, TAG then text
        when ESCAPED  then "{% raw %}{{#{$1}#{$2}#{$3}}}{% endraw %}"
        else               "{% raw %}#{text}{% endraw %}"
        end
      end
      tags = scan(source)
      return source if tags.empty?

      String.build do |io|
        pos = 0
        tags.each do |tag|
          io << source.byte_slice(pos, tag.range.begin - pos)
          if tag.closing?
            io << "{% endcall %}"
          elsif tag.paired?
            io << "{% call " << tag.name << '(' << arguments(tag.args) << ") %}"
          else
            io << "{{ " << tag.name << '(' << arguments(tag.args) << ") }}"
          end
          pos = tag.range.end
        end
        io << source.byte_slice(pos)
      end
    end

    # All shortcode tags, by byte range. A closing tag belongs to the nearest
    # open one of its name; whatever was opened in between has no closing
    # tag and stands alone.
    private def self.scan(source : String) : Array(Tag)
      open = [] of Tag
      tags = [] of Tag
      source.scan(CALL) do |any|
        next if any[0].matches?(RAW)
        m = any[0].match!(TAG)
        args = m[3]
        # `{{< x />}}` is Hugo's explicit form of a call without content.
        single = m[0].byte_at(m[0].bytesize - 4) === '/' && (args == "/" || args =~ /\s\/\z/)
        args = args.rchop('/').rstrip if single
        tag = Tag.new(identifier(m[2]), args, m[1] == "/", any.byte_begin(0)...any.byte_end(0))
        tags << tag
        if tag.closing?
          i = open.rindex { |t| t.name == tag.name }
          raise Error.new("unmatched closing shortcode {{< /#{m[2]} >}}") unless i
          open[i].paired = tag.paired = true
          open.truncate(0, i)
        elsif !single
          open << tag
        end
      end
      tags
    end

    # Hugo allows dashes in names; in Jinja they would mean subtraction.
    private def self.identifier(name : String) : String
      name.tr("-", "_")
    end

    private def self.arguments(args : String) : String
      list = [] of String
      pos = 0
      while m = ARG.match(args, pos)
        pos = m.end
        value = m[2]?.try(&.gsub("\\\"", "\"")) || m[3]?.try(&.gsub("\\'", "'")) || m[4]? || m[5]? || ""
        literal = %("#{value.gsub("\\", "\\\\").gsub('"', "\\\"")}")
        list << (m[1]? ? "#{identifier(m[1])}=#{literal}" : literal)
      end
      rest = args[pos..].strip
      raise Error.new("cannot read shortcode arguments from #{rest.inspect}") unless rest.empty?
      list.join(", ")
    end

    # Convert files. Without *write*, print to stdout. With it, replace each
    # `x.md` by a converted `x.md.j2` (a `.j2` file is converted in place).
    def self.run(paths : Array(String), write : Bool)
      paths.each do |path|
        source = File.read(path)
        raise Error.new("#{path}: not valid UTF-8") unless source.valid_encoding?
        begin
          converted = convert(source)
        rescue e : Error
          raise Error.new("#{path}: #{e.message}", cause: e)
        end
        if write
          target = path.ends_with?(".j2") ? path : path + ".j2"
          raise Error.new("#{target} exists") if target != path && File.exists?(target)
          File.write(target, converted)
          File.delete(path) unless target == path
          STDERR.puts "#{path} -> #{target}"
        else
          STDOUT << converted
        end
      end
    end
  end
end
