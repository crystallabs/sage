require "yaml"

module Sage
  # YAML front matter delimited by `---` lines at the very start of the file.
  module FrontMatter
    alias Data = Hash(String, YAML::Any)

    DELIM = "---"

    # Returns {data, body}. Files without front matter yield an empty hash
    # and the unchanged content.
    def self.split(source : String, origin : String = "<string>") : {Data, String}
      return {Data.new, source} unless range = locate(source, origin)

      yaml = source.byte_slice(range[0], range[1] - range[0])
      body = source.byte_slice(range[2])

      data = Data.new
      parsed = YAML.parse(yaml)
      if hash = parsed.as_h?
        hash.each { |k, v| data[k.to_s] = v }
      elsif !parsed.raw.nil?
        raise Error.new("#{origin}: front matter must be a mapping")
      end
      {data, body}
    rescue e : YAML::ParseException
      raise Error.new("#{origin}: invalid front matter: #{e.message}", cause: e)
    end

    # Byte offsets where the YAML starts and ends and where the body
    # starts, or nil without front matter. Some editors put a byte order
    # mark in front of it.
    def self.locate(source : String, origin : String = "<string>") : {Int32, Int32, Int32}?
      start = source.starts_with?('\uFEFF') ? '\uFEFF'.bytesize : 0
      return unless source.byte_at?(start) == DELIM.byte_at(0)
      first = next_line(source, start)
      return unless delimiter?(source, start, first)

      close = first
      loop do
        after = next_line(source, close)
        return {first, close, after} if delimiter?(source, close, after)
        raise Error.new("#{origin}: unterminated front matter") if after >= source.bytesize
        close = after
      end
    end

    # Byte offset of the line after the one that starts at *pos*.
    private def self.next_line(source : String, pos : Int32) : Int32
      (source.byte_index('\n'.ord, pos) || source.bytesize - 1) + 1
    end

    private def self.delimiter?(source : String, from : Int32, to : Int32) : Bool
      source.byte_slice(from, to - from).rstrip == DELIM
    end
  end
end
