require "./spec_helper"
require "log/spec"

private def get(dir : String, resource : String, base = "/") : HTTP::Client::Response
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  Sage::Server::Handler.new(dir, -> { 7 }, -> { base }).call(HTTP::Server::Context.new(HTTP::Request.new("GET", resource), response))
  response.close
  HTTP::Client::Response.from_io(io.rewind)
end

describe Sage::Server::Handler do
  base = File.expand_path("out/server", __DIR__)
  FileUtils.rm_rf(base)
  dir = File.join(base, "public")
  Dir.mkdir_p(File.join(dir, "sub"))
  Dir.mkdir_p(dir + "2")
  File.write(File.join(dir, "index.html"), "<body>home</body>")
  File.write(File.join(dir, "sub/index.html"), "sub")
  File.write(File.join(dir + "2", "s.txt"), "secret")

  it "serves files and directory indexes, with the reload script in html" do
    get(dir, "/").body.should match(/<body>home<script>.*"7".*<\/script><\/body>/m)
    get(dir, "/sub/").body.should start_with "sub<script>"
    get(dir, "/nope").status_code.should eq 404
    get(dir, "/__sage/generation").body.should eq "7"
  end

  it "logs requests, but not the polling of open tabs" do
    logger = Sage::Server::Logger.new
    logger.next = Sage::Server::Handler.new(dir, -> { 7 })
    Log.capture("http.server") do |logs|
      ["/__sage/generation", "/sub/"].each do |path|
        logger.call(HTTP::Server::Context.new(HTTP::Request.new("GET", path), HTTP::Server::Response.new(IO::Memory.new)))
      end
      logs.check(:info, /GET \/sub\//)
      logs.empty
    end
  end

  it "serves nothing outside the output directory" do
    ["/../public2/s.txt", "/%2e%2e/public2/s.txt", "/../../server/public2/s.txt"].each do |path|
      get(dir, path).status_code.should eq 403
    end
    get(dir, "/%00").status_code.should eq 400
  end

  it "redirects directories to their url with a slash, on this host only" do
    get(dir, "/sub?a=1").headers["Location"].should eq "/sub/?a=1"
    get(dir, "//sub").headers["Location"].should eq "/sub/"
  end

  it "serves a site with a path below that path only" do
    get(dir, "/a/b/", "/a/b/").body.should start_with "<body>home"
    get(dir, "/a/b/sub/", "/a/b/").body.should start_with "sub"
    get(dir, "/__sage/generation", "/a/b/").body.should eq "7"
    {"/" => "/a/b/", "/a/b" => "/a/b/", "/a/b/sub?x=1" => "/a/b/sub/?x=1"}.each do |from, to|
      get(dir, from, "/a/b/").headers["Location"].should eq to
    end
    ["/sub/", "/a/", "/a/bc/"].each { |path| get(dir, path, "/a/b/").status_code.should eq 404 }
    get(dir, "/a/b/../../../public2/s.txt", "/a/b/").status_code.should eq 403
    get(dir, "/a%20b/sub/", "/a%20b/").status_code.should eq 200
  end
end
