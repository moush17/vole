# A program that runs for months: what a crash of `Vole` leaves behind.
Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.LifeTest do
  use ExUnit.Case
  @moduletag skip: Vole.TestSetup.skip()
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")

  setup do
    Vole.TestSetup.no_demo()
    on_exit(&Vole.TestSetup.no_demo/0)
  end

  defp memory do
    [_, kb] = Regex.run(~r/VmRSS:\s+(\d+)/, File.read!("/proc/self/status"))
    div(String.to_integer(kb), 1024)
  end
  # Another process asks for pictures, so the end comes in the middle of one.
  defp crash do
    old = Process.whereis(Vole)
    {_, ref} = spawn_monitor(fn -> Enum.each(Stream.cycle([1]), fn _ -> Vole.read() end) end)
    Process.sleep(:rand.uniform(60))
    Process.exit(old, :kill)
    receive do {:DOWN, ^ref, _, _, _} -> :ok end
    Enum.find(1..1000, fn _ -> (pid = Process.whereis(Vole)) != nil and pid != old || Process.sleep(10) != :ok end)
    {_, _, _} = Vole.read()
    :ok
  end

  @tag skip: not File.exists?("/proc/self/status") || Vole.TestSetup.skip()
  @tag capture_log: true
  test "the memory of the card comes back after a crash in the middle of a picture" do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo, max_restarts: 1000)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {400, 320}, fonts: %{reg: @font}, layer: System.get_env("VOLE_LAYER") == "1")
    :ok = Vole.show([{:rect, 0, 0, 400, 320, fill: "f1ece0"}, {:text, 20, 80, 32, "2b2118", "Hello", []}])
    # The first ones fill what the BEAM and the driver keep.
    for _ <- 1..2, do: crash()
    before = memory()
    for _ <- 1..5, do: crash()
    now = memory()
    IO.puts("memory: #{before} MB, and #{now} MB after 5 crashes")
    assert now - before < 100
  end

  # A release has only the applications that this list names.
  test "each module that Vole calls is in an application that it names" do
    {:ok, all} = :application.get_key(:vole, :modules)
    {:ok, named} = :application.get_key(:vole, :applications)
    calls = for m <- all, {:ok, {_, [imports: list]}} = :beam_lib.chunks(:code.which(m), [:imports]), {to, _, _} <- list, to not in all, uniq: true, do: to
    apps = for m <- calls, file = :code.which(m), is_list(file), uniq: true, do: file |> Path.split() |> Enum.at(-3) |> String.split("-") |> hd() |> String.to_atom()
    # The compiler comes with Elixir, and the build folder of Vole has the protocols.
    assert apps -- [:compiler, :vole | named] == []
  end

  @tag capture_log: true
  test "the code of Vole loads again while it runs, and a DynamicSupervisor can hold it" do
    {:ok, dynamic} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, vole} = Vole.open(supervisor: dynamic, window: false, size: {40, 32}, fonts: %{reg: @font})
    # The second time purges what ran at the start.
    for _ <- 1..2, m <- [Vole.Vk.Door, Vole.Vk.Call, Vole.Screen, Vole] do
      refute :code.purge(m)
      assert :code.load_file(m) == {:module, m}
    end
    :ok = Vole.show([{:rect, 0, 0, 40, 32, fill: "ff0000"}])
    assert {40, 32, <<255, 0, 0, 255, _::binary>>} = Vole.read()
    assert Process.whereis(Vole) == vole
    :ok = Vole.close()
    DynamicSupervisor.stop(dynamic)
  end

  # A `Vole` with a picture. After `work`, it is killed, and the next one must draw in `limit` ms. Gives back the log.
  defp starts_again(limit, work) do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, old} = Vole.open(supervisor: Demo, window: false, features: [VkPhysicalDeviceVulkan12Features: %{timelineSemaphore: true}], size: {64, 64}, fonts: %{reg: @font}, layer: System.get_env("VOLE_LAYER") == "1")
    :ok = Vole.show([{:rect, 0, 0, 64, 64, fill: "ff0000"}])
    work.()
    ExUnit.CaptureLog.capture_log(fn ->
      from = System.monotonic_time(:millisecond)
      Process.exit(old, :kill)
      assert Enum.find(1..div(limit, 10), fn _ -> Process.whereis(Vole) not in [nil, old] || Process.sleep(10) != :ok end)
      assert {64, 64, <<255, 0, 0, 255, _::binary>>} = Vole.read()
      assert System.monotonic_time(:millisecond) - from < limit
    end)
  end

  test "a wait of the program on another device holds up neither the end of the card nor the next start" do
    alias Vole.{Vk, Vk.Call}
    # A device of the program, before `Vole` gives its own functions to all processes.
    Call.bind()
    {:VK_SUCCESS, [instance]} = Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}}, nil, :out)
    Call.bind(instance)
    {:VK_SUCCESS, [_, [card | _]]} = Vk.vkEnumeratePhysicalDevices(instance, :out, {:out, 8})
    {:VK_SUCCESS, [device]} = Vk.vkCreateDevice(card, %{pQueueCreateInfos: [%{queueFamilyIndex: 0, pQueuePriorities: [1.0]}]}, nil, :out)
    Call.bind(instance, device)
    functions = :persistent_term.get(Vk)
    play = fn name, args -> hd(Call.play([{name, args}], &functions[&1])) end
    {nil, [queue]} = play.(:vkGetDeviceQueue, [device, 0, 0, :out])
    {:VK_SUCCESS, [fence]} = play.(:vkCreateFence, [device, %{}, nil, :out])
    waiter = Task.async(fn -> play.(:vkWaitForFences, [device, 1, [fence], true, 0xFFFF_FFFF_FFFF_FFFF]) end)

    log = starts_again(10_000, fn -> :ok end)
    refute log =~ "old card"
    assert Vole.close() == :ok and Vole.Vk.Door.card_left() == []
    assert Task.yield(waiter, 0) == nil
    {:VK_SUCCESS, []} = play.(:vkQueueSubmit, [queue, 0, [], fence])
    assert {:VK_SUCCESS, []} = Task.await(waiter)
    for {name, args} <- [vkDestroyFence: [device, fence, nil], vkDestroyDevice: [device, nil], vkDestroyInstance: [instance, nil]], do: play.(name, args)
  end

  @tag timeout: 120_000
  test "a driver that does not come back does not keep `Vole` from a new start" do
    me = self()
    log = starts_again(45_000, fn ->
      {s, open} = Vole.card(fn s -> {s, Vole.TestSetup.stuck(s)} end)
      # This wait has the lock of the queue when the card has one queue only.
      send(me, {:open, open, Task.async(fn -> Vole.Vk.vkQueueWaitIdle(s.uploads) end)})
      Process.sleep(100)
    end)
    assert length(String.split(log, "the old card did not end")) == 2
    {open, waiter} = receive do {:open, open, waiter} -> {open, waiter} end
    assert Task.yield(waiter, 0) == nil
    # The next crash does not wait for that card again, and all works beside it.
    assert Vole.close() == :ok
    Vole.TestSetup.no_demo()
    refute starts_again(10_000, fn -> :ok end) =~ "old card"
    open.()
    assert {:VK_SUCCESS, []} = Task.await(waiter)
  end
end
