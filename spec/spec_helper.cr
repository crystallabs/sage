require "spec"
require "json"
require "../src/sage"

FIXTURES = File.expand_path("fixtures", __DIR__)
EXAMPLE  = File.expand_path("../example", __DIR__)
MINIMA   = File.expand_path("../themes/minima/exampleSite", __DIR__)

def load_fixture(name : String, drafts = false) : Sage::Site
  Sage::Site.new(Sage::Config.load(File.join(FIXTURES, name)), drafts: drafts)
end

# Writes a throwaway site under spec/out and returns its root. Layouts that
# print the content are supplied unless given.
def make_site(name : String, files : Hash(String, String)) : String
  root = File.expand_path("out/#{name}", __DIR__)
  FileUtils.rm_rf(root)
  defaults = {"config.yml" => "title: T\n", "content/index.md" => "home",
              "layouts/page.html.j2" => "{{ content }}", "layouts/list.html.j2" => "{{ content }}"}
  defaults.merge(files).each do |rel, text|
    path = File.join(root, rel)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, text)
  end
  root
end

def build_site(name : String, files : Hash(String, String), **options) : String
  Sage::Builder.build(make_site(name, files), **options, log: IO::Memory.new).config.output_dir
end
