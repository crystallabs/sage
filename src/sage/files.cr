module Sage
  # Directory listings. Not globs, so that a directory whose path contains
  # `[`, `{` or `*` works like any other.
  module Files
    # Every file under *dir*, relative to it, sorted. Names starting with a
    # dot are left out unless *hidden*. Symbolic links to directories are
    # not entered. Empty when *dir* does not exist.
    def self.list(dir : String, hidden : Bool = false) : Array(String)
      found = [] of String
      collect(dir, "", hidden, found) if Dir.exists?(dir)
      found.sort!
    end

    private def self.collect(dir : String, prefix : String, hidden : Bool, found : Array(String))
      Dir.each_child(dir) do |name|
        next if name.starts_with?('.') && !hidden
        path = File.join(dir, name)
        if File.directory?(path)
          collect(path, "#{prefix}#{name}/", hidden, found) unless File.symlink?(path)
        elsif File.file?(path)
          found << prefix + name
        end
      end
    rescue File::NotFoundError # removed while being listed
    end
  end
end
