defmodule VoleTest.Bus do
  @moduledoc "A D-Bus of a test, with the program `dbus-daemon`, and a made-up portal on it that says the theme. Nothing here touches the bus of the person."
  alias Vole.Dbus

  @settings "org.freedesktop.portal.Settings"
  @key ["org.freedesktop.appearance", "color-scheme"]

  @doc "For the tag `skip:` of a test that needs it: false, or what is missing."
  def skip, do: if(System.find_executable("dbus-daemon"), do: false, else: "no dbus-daemon")

  @doc "Starts a bus with its socket in this folder: `{address, port}`. It ends with the port, or with the BEAM: the shell reads until then, and ends the pid that it started."
  def start(folder) do
    config = Path.join(folder, "bus.conf")
    File.write!(config, """
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig><type>session</type><listen>unix:path=#{folder}/bus</listen><auth>EXTERNAL</auth>
    <policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
    """)
    script = ~S(dbus-daemon --config-file="$1" --print-address --nofork & read -r _; kill $!; wait $!)
    port = Port.open({:spawn_executable, "/bin/sh"}, [:binary, args: ["-c", script, "sh", config]])
    receive do {^port, {:data, address}} -> {String.trim(address), port} after 5000 -> raise "dbus-daemon says no address" end
  end
  def stop({"unix:path=" <> path, port}) do
    if Port.info(port), do: Port.close(port)
    [path | _] = String.split(path, ",")
    Enum.find(1..500, fn _ -> not File.exists?(path) || Process.sleep(10) != :ok end) || raise "dbus-daemon does not end"
  end

  @doc """
  A portal with this number for the theme (nil: it does not know the setting). `{:set, number}` changes it, and `{:late, milliseconds}` makes it slow. The first version has only `Read`.
  It ends with the process that started it.
  """
  def portal(address, value, version \\ 2) do
    me = self()
    pid = spawn_link(fn ->
      {:ok, bus} = Dbus.start_link(address: address, owner: self())
      receive do {:dbus, ^bus, {:up, _}} -> :ok end
      {:ok, [1]} = Dbus.call(bus, {"org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName"}, "su", ["org.freedesktop.portal.Desktop", 4])
      send(me, {:portal, self()})
      portal(%{bus: bus, value: value, version: version, late: 0})
    end)
    receive do {:portal, ^pid} -> pid after 5000 -> raise "no portal" end
  end
  defp portal(st) do
    portal(receive do
      {:set, value} ->
        Dbus.emit(st.bus, {"/org/freedesktop/portal/desktop", @settings, "SettingChanged"}, "ssv", @key ++ [{"u", value}])
        %{st | value: value}
      {:late, late} -> %{st | late: late}
      {:dbus, _, {:call, call}} -> Process.sleep(st.late); answer(st, call); st
      _ -> st
    end)
  end
  defp answer(st, %{interface: @settings, member: "ReadOne", args: @key} = call) when st.version == 2 and st.value != nil, do: Dbus.reply(st.bus, call, "v", [{"u", st.value}])
  defp answer(st, %{interface: @settings, member: "Read", args: @key} = call) when st.value != nil, do: Dbus.reply(st.bus, call, "v", [{"v", {"u", st.value}}])
  defp answer(st, %{member: member} = call) when member == "Read" or (member == "ReadOne" and st.version == 2), do: Dbus.fail(st.bus, call, "org.freedesktop.portal.Error.NotFound", "Requested setting not found")
  defp answer(st, call), do: Dbus.fail(st.bus, call, "org.freedesktop.DBus.Error.UnknownMethod", "No such method")
end
