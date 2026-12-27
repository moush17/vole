# The demo with no window, as a picture in a file: mix run demo/picture.exs <demo.png> <font.ttf>
[file, font] = System.argv()
System.put_env(%{"VOLE_WINDOW" => "0", "VOLE_FONT" => font})
Code.require_file("demo.ex", __DIR__)
{:ok, _} = Demo.start()
{:ok, _} = Vole.open(Demo.options())
# The three processes show their parts, and the text comes to its place in 300 ms.
Process.sleep(1000)
{w, _, pixels} = Vole.read()
Vole.Png.write(file, w, pixels)
Supervisor.stop(Demo)
