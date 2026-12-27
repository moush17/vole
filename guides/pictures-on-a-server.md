# Charts and pictures on a server with no screen

A server makes a chart for a page, a report as a PDF, or a picture for a mail. No window opens, and no graphics card is needed.

## What the server needs

| You want | The server needs |
|---|---|
| SVG or PDF | a font |
| PNG, or the pixels | a font, and a driver for Vulkan 1.4. The one of Mesa draws on the processor |

On Debian and Ubuntu, these packages have it all:

```
apt-get install libvulkan1 mesa-vulkan-drivers fonts-dejavu-core
```

Mesa must be version 25.0 or newer. Debian 13 has it, and so has Ubuntu 24.04 with its updates. Add `{:vole, github: "moush17/vole"}` to `deps` in `mix.exs`, and call `mix deps.get`. It builds a small native part, so it also needs `g++`.

## The chart

A chart is a list of items: rectangles, lines and texts with their places in pixels. This module makes one from your numbers. The first line of each program here is the name of its file, in a project made with `mix new hello --sup`:

```elixir
# lib/hello/chart.ex
defmodule Hello.Chart do
  @moduledoc "A chart with a bar for each value, 640 x 360."
  @size {640, 360}

  def svg(title, values), do: Vole.svg(items(title, values), @size, title: title)
  def pdf(title, values), do: Vole.pdf([{items(title, values), @size}], title: title)

  @doc "The bytes of a PNG with two pixels for each one of the chart, so it is sharp on a phone."
  def png(title, values) do
    {w, h} = @size
    Vole.png([{:group, [scale: 2], items(title, values)}], {w * 2, h * 2})
  end

  def items(title, values) do
    {w, h} = @size
    # Over 0, also when all values are 0. A chart needs one value or more.
    top = values |> Enum.map(&elem(&1, 1)) |> Enum.max() |> max(0.01)
    step = (w - 100) / length(values)
    blue = {:gradient, {:line, {0, 70}, {0, 310}}, [{0, "2f80ed"}, {1, "9cc4f8"}], []}

    [
      {:rect, 0, 0, w, h, fill: "ffffff"},
      {:text, 50, 40, 20, "202020", title, font: :bold},
      for i <- 0..4 do
        y = 310 - i * 55
        [{:line, {50, y}, {w - 50, y}, 1, "e0e0e0"}, {:text, 14, y + 4, 12, "707070", "#{round(top * i / 4)}", []}]
      end,
      for {{name, value}, i} <- Enum.with_index(values) do
        {x, tall} = {50 + i * step, 220 * value / top}
        [{:rect, x + step * 0.15, 310 - tall, step * 0.7, tall, fill: blue, radius: 3}, {:text, x + step * 0.3, 332, 13, "404040", name, []}]
      end
    ]
  end
end
```

## SVG and PDF

Both have paths in place of pixels, so they are sharp at each size, and a person can search their text. They need no driver, and `Vole.open/1` is not called. Save this as `files.exs`, and run it with `mix run files.exs`:

```elixir
# files.exs
values = [{"Jan", 120}, {"Feb", 180}, {"Mar", 150}, {"Apr", 240}, {"May", 210}, {"Jun", 300}]

File.write!("chart.svg", Hello.Chart.svg("Cups of coffee", values))
File.write!("chart.pdf", Hello.Chart.pdf("Cups of coffee", values))
```

An SVG can stand inside of a page of HTML as it is. Its strings are safe there, also when they come from a stranger.

## PNG

For pixels, Vole must run. `window: false` says that it opens no window:

```elixir
# png.exs
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, window: false)
values = [{"Jan", 120}, {"Feb", 180}, {"Mar", 150}, {"Apr", 240}, {"May", 210}, {"Jun", 300}]

File.write!("chart.png", Hello.Chart.png("Cups of coffee", values))
```

Run it with `mix run png.exs`. When no driver is there, or an old one, the error of `Vole.open/1` names it and says what to install.

## In a web server

Open Vole one time, when the application starts, after its supervisor is there:

```elixir
# lib/hello/application.ex
defmodule Hello.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = []

    with {:ok, pid} <- Supervisor.start_link(children, strategy: :one_for_one, name: Hello.Supervisor) do
      {:ok, _} = Vole.open(supervisor: Hello.Supervisor, window: false)
      {:ok, pid}
    end
  end
end
```

Then each process can call `Hello.Chart.png/2`, also many at the same time. In a controller of Phoenix, send the bytes with `put_resp_content_type(conn, "image/png")` and `send_resp(conn, 200, png)`.

- With no driver for Vulkan, `Vole.open/1` raises here, and the whole server does not start. Its error says what is missing.
- One process of Vole draws all pictures, one after the other. Keep a picture that many people ask for.
- A wrong item raises in the process that asked, and Vole goes on.
- A fault in a driver can end the whole BEAM. When your server must not stop, give Vole a BEAM of its own, or send an SVG.
- With a font of your own, a chart looks the same on each server: `fonts: %{reg: Application.app_dir(:hello, "priv/Inter.ttf")}` in `Vole.open/1`, and the same option in `Vole.svg/3` and `Vole.pdf/2`. `app_dir` finds the file in a release too.
- `g++` is only for `mix compile`. The server that runs the release needs no compiler.

## Next

`Vole.Items` has all that you can draw, such as curves, images and shadows. `Vole.Text.layout/2` breaks a text into rows and puts it in the middle or at the right.
