defmodule Vole.Pad.Windows do
  @moduledoc false
  # Gamepads of Windows: XInput has four places and no events, so the process asks for the state of each pad again and again.
  import Bitwise
  alias Vole.Vk.Door

  @places 0..3
  # Milliseconds.
  @often 4
  @buttons [{0x1, :up}, {0x2, :down}, {0x4, :left}, {0x8, :right}, {0x10, :start}, {0x20, :back}, {0x40, :left_stick}, {0x80, :right_stick},
            {0x100, :left_shoulder}, {0x200, :right_shoulder}, {0x1000, :south}, {0x2000, :east}, {0x4000, :west}, {0x8000, :north}]

  # `ask` takes a place and gives the result of XInputGetState, 0 when a pad is there, and the 16 bytes of XINPUT_STATE.
  def new(opts), do: %{ask: opts[:ask] || system(), fine: if(opts[:ask], do: opts[:fine] || fn _ -> :ok end, else: &fine/1), pads: %{}, asks: false, quick: false}

  # Windows takes much longer for an empty place than for a pad, so only `look/1` asks for those.
  def look(st) do
    {events, st} = for i <- @places, not is_map_key(st.pads, i), {0, state} <- [st.ask.(i)], reduce: {[], st} do
      {all, st} -> {all ++ [{:on, i, "Xbox controller"} | events(i, state)], put_in(st.pads[i], state)}
    end
    {events, again(st)}
  end
  defp again(%{quick: quick, pads: pads} = st) when quick != (pads != %{}) do
    st.fine.(not quick)
    again(%{st | quick: not quick})
  end
  defp again(%{asks: false, quick: true} = st), do: (Process.send_after(self(), :ask, @often); %{st | asks: true})
  defp again(st), do: st

  @doc "Lets a wait end after each ms, or takes that back. Without it a wait of Windows ends each 15.6 ms only."
  def fine(on) do
    at = Door.symbol("winmm", if(on, do: "timeBeginPeriod", else: "timeEndPeriod"))
    with(at when at != 0 <- at, {calls, block, places} = Vole.Window.Windows.layout(at, [1], ""), do: Door.play(calls, block, places))
    :ok
  end

  def info(:ask, st) do
    {events, st} = for {i, old} <- st.pads, reduce: {[], st} do
      {all, st} ->
        case st.ask.(i) do
          # The number of the packet is in it, so the same bytes are no news.
          {0, ^old} -> {all, st}
          {0, state} -> {all ++ events(i, state), put_in(st.pads[i], state)}
          _ -> {all ++ [{:off, i}], %{st | pads: Map.delete(st.pads, i)}}
        end
    end
    {events, again(%{st | asks: false})}
  end
  def info(_, st), do: {[], st}

  def close(st), do: st.quick && st.fine.(false)

  # In XInput up is above 0.
  defp events(i, <<_packet::32, buttons::little-16, lt, rt, lx::little-signed-16, ly::little-signed-16, rx::little-signed-16, ry::little-signed-16>>) do
    for({bit, name} <- @buttons, do: {:button, i, name, (buttons &&& bit) != 0}) ++
      [{:axis, i, :left_trigger, lt / 255}, {:axis, i, :right_trigger, rt / 255},
       {:axis, i, :left_x, stick(lx)}, {:axis, i, :left_y, stick(-ly)}, {:axis, i, :right_x, stick(rx)}, {:axis, i, :right_y, stick(-ry)}]
  end
  defp stick(v), do: (v |> max(-32767) |> min(32767)) / 32767

  @doc "The function that asks Windows. Without XInput each place is empty."
  def system do
    case Enum.find_value(~w(xinput1_4 xinput9_1_0), 0, &(with 0 <- Door.symbol(&1, "XInputGetState"), do: nil)) do
      0 -> :logger.warning("Windows has no XInput, so there are no gamepads"); fn _ -> {1167, <<0::128>>} end
      at -> fn i ->
        {calls, block, places} = Vole.Window.Windows.layout(at, [i, {:at, 0}], <<0::128>>)
        {<<result::little-32, _::32>>, <<_::128, state::binary-size(16)>>} = Door.play(calls, block, places)
        {result, state}
      end
    end
  end
end
