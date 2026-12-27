defmodule Vole.Pad.Linux do
  @moduledoc false
  # Gamepads of Linux: `/dev/input/js*` has the events, and `/sys` says which button and axis has which number.
  # A read of such a file waits for the next event, and would hold a thread of the BEAM until then. So a port of the kind `:fd` reads it: the BEAM waits for all its files together, and nothing runs while nothing moves.
  # `:prim_file.get_handle/1`, which has no docs, gives the number of the open file.
  # `:file` opens the file, because the port does not close it, and `:file` does when the process ends, also when somebody kills it.
  import Bitwise

  # JS_EVENT_BUTTON and JS_EVENT_AXIS. JS_EVENT_INIT, 0x80, comes with them for the state at the start, and again after the kernel lost events.
  @button 1
  @axis 2
  # A port does not wait for its reader. With more messages than this the pad is gone until the next look.
  @flood 10_000
  # The makers whose drivers use BTN_NORTH and BTN_WEST for the place. The others use the same numbers for the letters X and Y, and their X is at the left. SDL has the rule for Sony.
  @places ~w(054c 057e)

  # The numbers of `linux/input-event-codes.h`.
  @buttons %{0x130 => :south, 0x131 => :east, 0x133 => :north, 0x134 => :west, 0x136 => :left_shoulder, 0x137 => :right_shoulder, 0x13A => :back, 0x13B => :start, 0x13C => :guide,
             0x13D => :left_stick, 0x13E => :right_stick, 0x220 => :up, 0x221 => :down, 0x222 => :left, 0x223 => :right}
  @cross 0x220..0x223
  # BTN_TRIGGER_HAPPY1 to 4: the cross of some Xbox pads in older kernels.
  @happy %{0x2C0 => :left, 0x2C1 => :right, 0x2C2 => :up, 0x2C3 => :down}

  def new(opts), do: %{dev: opts[:dev] || "/dev/input", sys: opts[:sys] || "/sys/class/input", pads: %{}, refused: %{}}

  def look(st) do
    files = case File.ls(st.dev) do
      {:ok, all} -> all |> Enum.filter(&(&1 =~ ~r/\Ajs\d{1,9}\z/)) |> Enum.sort_by(&String.to_integer(String.trim_leading(&1, "js")))
      _ -> []
    end
    Enum.reduce(files -- Enum.map(st.pads, fn {_, p} -> p.file end), {[], %{st | refused: Map.take(st.refused, files)}}, fn file, {events, st} ->
      with {_, _} = map <- map(st, file), {:ok, h} <- :file.open(Path.join(st.dev, file), [:read, :raw, :binary, :device]) do
        <<fd::native-32>> = :prim_file.get_handle(h)
        port = Port.open({:fd, fd, fd}, [:in, :binary])
        {events ++ [{:on, file, name(st, file)}], put_in(st.pads[port], %{file: file, h: h, map: map, rest: ""})}
      else
        {:error, why} when why != :enoent -> {events, refuse(st, file, why)}
        _ -> {events, st}
      end
    end)
  end

  # The system makes the file first and gives the rights a moment later. So the log waits for the second time.
  defp refuse(st, file, why) do
    times = Map.get(st.refused, file, 0) + 1
    if times == 2, do: :logger.warning("the gamepad #{Path.join(st.dev, file)} does not open: #{:file.format_error(why)}. The user needs the right to read this file")
    put_in(st.refused[file], times)
  end

  defp about(st, file, what), do: File.read(Path.join([st.sys, file, "device", what]))
  defp name(st, file) do
    case about(st, file, "name") do
      {:ok, name} when name not in ["", "\n"] -> name |> String.replace_invalid() |> String.trim()
      _ -> "Gamepad"
    end
  end

  # nil for a file with no button of a pad: the sensors for the motion of a pad have a file of their own, and so do the receivers of some mice and keyboards.
  defp map(st, file) do
    with {:ok, keys} <- about(st, file, "capabilities/key"), {:ok, axes} <- about(st, file, "capabilities/abs") do
      vendor = case about(st, file, "id/vendor") do {:ok, v} -> String.trim(v); _ -> "" end
      map(keys, axes, vendor)
    else
      _ -> {%{}, %{}}
    end
  end

  @doc """
  What the numbers of the buttons and of the axes mean: `{%{number => meaning}, %{number => meaning}}`, or nil when it is no pad. The texts are those of `/sys`.
  A meaning is `{:button, name}`, `{:axis, name}`, `{:trigger, name}`, `{:cross, name, name}` or `:nothing`. A number that is not there has no place.
  """
  def map(keys, axes, vendor) do
    axes = bits(axes)
    # The order of `joydev_connect` in the kernel: from BTN_JOYSTICK up, and then those from BTN_MISC on.
    {low, high} = keys |> bits() |> Enum.filter(& &1 >= 0x100) |> Enum.split_while(& &1 < 0x120)
    keys = high ++ low
    cross = Enum.all?(@cross, & &1 in keys)
    hats = 0x10 in axes and 0x11 in axes
    happy = Enum.all?(Map.keys(@happy), & &1 in keys)
    names = cond do
      cross or hats -> @buttons
      # A flight stick with many buttons has these codes too, but not BTN_SOUTH.
      happy and 0x130 in keys -> Map.merge(@buttons, @happy)
      true -> @buttons
    end
    names = if vendor in @places, do: names, else: %{names | 0x133 => :west, 0x134 => :north}
    {triggers, sticks} = axis_names(axes)
    buttons = Map.new(names, fn {code, name} -> {code, {:button, name}} end)
    # A trigger that is an axis and a button is only the axis.
    buttons = Map.merge(buttons, %{0x138 => if(triggers[:left_trigger], do: :nothing, else: {:trigger, :left_trigger}), 0x139 => if(triggers[:right_trigger], do: :nothing, else: {:trigger, :right_trigger})})
    # The receiver of the wireless Xbox 360 pads has the cross as an axis and as these buttons.
    buttons = if happy and hats and vendor == "045e", do: Map.merge(buttons, Map.new(@happy, fn {code, _} -> {code, :nothing} end)), else: buttons
    axis = Map.merge(Map.new(sticks, fn {name, code} -> {code, {:axis, name}} end), Map.new(triggers, fn {name, code} -> {code, {:trigger, name}} end))
    axis = if hats and not cross, do: Map.merge(axis, %{0x10 => {:cross, :left, :right}, 0x11 => {:cross, :up, :down}}), else: axis
    if Enum.any?(keys, & &1 in 0x120..0x13E or &1 in @cross or &1 in 0x2C0..0x2E7), do: {numbers(keys, buttons), numbers(axes, axis)}
  end
  defp numbers(codes, names), do: for({code, n} <- Enum.with_index(codes), name = names[code], into: %{}, do: {n, name})

  # ABS_X, Y, Z, RX, RY and RZ are 0 to 5. Most drivers have the right stick at RX and RY and the triggers at Z and RZ.
  # Many pads with Bluetooth have the stick at Z and RZ, and the triggers at ABS_BRAKE and ABS_GAS. The Steam pads have the triggers at ABS_HAT2Y and ABS_HAT2X.
  defp axis_names(axes) do
    pair = fn a, b, names -> if a in axes and b in axes, do: Enum.zip(names, [a, b]) end
    triggers = [:left_trigger, :right_trigger]
    right = pair.(3, 4, [:right_x, :right_y])
    found = pair.(0x15, 0x14, triggers) || pair.(0xA, 0x9, triggers) || (right && pair.(2, 5, triggers)) || []
    {Map.new(found), (pair.(0, 1, [:left_x, :left_y]) || []) ++ (right || pair.(2, 5, [:right_x, :right_y]) || [])}
  end

  # Numbers of 64 bits in hex, the highest one first and with no zeros before it.
  defp bits(text) do
    for {word, i} <- text |> String.split() |> Enum.reverse() |> Enum.with_index(), {v, ""} <- [Integer.parse(word, 16)], bit <- 0..63, (v >>> bit &&& 1) == 1, do: i * 64 + bit
  end

  def info({port, {:data, new}}, %{pads: pads} = st) when is_map_key(pads, port) do
    pad = pads[port]
    case Process.info(self(), :message_queue_len) do
      {_, n} when n > @flood -> gone(st, port)
      _ -> {events, rest} = events(pad.rest <> new, pad.file, pad.map, []); {events, put_in(st.pads[port].rest, rest)}
    end
  end
  # The end of the file, or ENODEV for a pad that is gone.
  def info({:EXIT, port, _}, %{pads: pads} = st) when is_map_key(pads, port), do: gone(st, port)
  def info(_, st), do: {[], st}

  defp gone(st, port) do
    {pad, pads} = Map.pop!(st.pads, port)
    shut(port, pad)
    {[{:off, pad.file}], %{st | pads: pads}}
  end

  def close(st), do: Enum.each(st.pads, fn {port, pad} -> shut(port, pad) end)
  # First the port, or the BEAM waits for a file that is closed.
  defp shut(port, pad) do
    try do Port.close(port) rescue ArgumentError -> :ended end
    :file.close(pad.h)
  end

  @doc "The events of `struct js_event`, and the bytes of one that is not whole."
  def events(<<_time::32, v::native-signed-16, type, n, rest::binary>>, file, {buttons, axes} = map, all) do
    more = case type &&& 0x7F do
      @button -> button(Map.get(buttons, n, {:button, {:button, n}}), file, v != 0)
      @axis -> axis(Map.get(axes, n, {:axis, {:axis, n}}), file, first(type, max(v, -32767)))
      _ -> []
    end
    events(rest, file, map, Enum.reverse(more, all))
  end
  def events(rest, _, _, all), do: {Enum.reverse(all), rest}

  # A pad that sent nothing yet has 0 in the kernel. For a stick that counts from 0 to 255 this is its end, and not its middle. So no stick starts there.
  defp first(type, -32767) when type >= 0x80, do: :none
  defp first(_, v), do: v

  defp button({:button, name}, file, on), do: [{:button, file, name, on}]
  defp button({:trigger, name}, file, on), do: [{:axis, file, name, if(on, do: 1.0, else: 0.0)}]
  defp button(:nothing, _, _), do: []
  defp axis({:axis, name}, file, :none), do: [{:axis, file, name, 0.0}]
  defp axis(meaning, file, :none), do: axis(meaning, file, -32767)
  defp axis({:axis, name}, file, v), do: [{:axis, file, name, v / 32767}]
  defp axis({:trigger, name}, file, v), do: [{:axis, file, name, (v + 32767) / 65534}]
  defp axis({:cross, low, high}, file, v), do: [{:button, file, low, v < -16384}, {:button, file, high, v > 16384}]
end
