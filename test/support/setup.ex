# What the tests share. Each file that needs it loads it by itself, because a file can also run without mix.
defmodule Vole.TestSetup do
  alias Vole.Vk
  alias Vole.Vk.{Call, Door}

  @doc "The place for a file that a test writes: in `VOLE_OUT`, or in a temporary folder."
  def out(name) do
    folder = System.get_env("VOLE_OUT") || Path.join(System.tmp_dir!(), "vole-test")
    File.mkdir_p!(folder)
    Path.join(folder, name)
  end

  @doc "The bytes of a file with 1 to 8 of them changed."
  def changed(file) do
    Enum.reduce(1..:rand.uniform(8), file, fn _, file ->
      at = :rand.uniform(byte_size(file)) - 1
      <<head::binary-size(^at), _, rest::binary>> = file
      <<head::binary, :rand.uniform(256) - 1, rest::binary>>
    end)
  end

  @doc """
  Ends the supervisor `Demo` that a test left behind. After a test that failed, it can be on its way out already, and then the stop exits.
  Then it waits until no `Vole` is there, because the supervisor of a test ends a moment after its test.
  """
  def no_demo do
    try do if(pid = Process.whereis(Demo), do: Supervisor.stop(pid)) catch :exit, _ -> :ok end
    Enum.find(1..500, fn _ -> (Process.whereis(Vole) == nil and :ets.whereis(Vole) == :undefined) || Process.sleep(10) != :ok end)
    :ok
  end

  @doc "The program `spirv-val` of the Vulkan SDK, that checks shaders: the file in `VOLE_SPIRV_VAL`, or the one on the PATH. Without it, nil."
  def validator do
    file = System.get_env("VOLE_SPIRV_VAL") || System.find_executable("spirv-val")
    if file && File.exists?(file), do: file, else: (IO.puts("skipped: the check of the shaders, because there is no spirv-val"); nil)
  end

  @doc "False when `spirv-val` is older than v2025.3. Such a one says that a right mesh shader with a `cull` is wrong, and Ubuntu 24.04 has it."
  def checks_meshes? do
    with file when file != nil <- validator(), {text, 0} <- System.cmd(file, ["--version"]), [version] when version < "v2025.3" <- Regex.run(~r/v\d{4}\.\d+/, text) do
      IO.puts("skipped: the check of the mesh shaders, because spirv-val #{version} is too old. It must be v2025.3 or newer")
      false
    else
      _ -> true
    end
  end

  @doc "For the tag `skip:` of a test that needs the card with these extensions and features, or `hardware` for no driver in software: false, or what is missing."
  def skip(needs \\ []) do
    case :persistent_term.get(__MODULE__) do
      why when is_binary(why) -> why
      has -> if (lacks = needs -- has) != [], do: say("this card has no #{Enum.join(lacks, ", ")}"), else: false
    end
  end
  defp say(why), do: (IO.puts("skipped: some tests, because #{why}"); why)

  @doc "The bytes of an order with one image for a card that is not there: each function of Vulkan is one of the system that answers 0 to a 0. `log` is an address with room for one frame, or 0."
  def order(window, id, log, zero \\ zero()) do
    head = [id, 0, 0, 1] ++ List.duplicate(zero, 6) ++ [window, 0, 0, 0, 0, 0, log, if(log == 0, do: 0, else: 1), 0, 0, 0, 0, 0, 1]
    for v <- head ++ [1, 0, 1, 1] ++ [1, 2], into: <<>>, do: <<v::little-64>>
  end

  def zero, do: if(:os.type() == {:win32, :nt}, do: Door.symbol("user32", "IsWindow"), else: Door.symbol("libc", "abs"))

  @doc """
  Gives the queue `uploads` of a card work that waits for a number which only the function that comes back gives. Then each wait for the queue or the device comes back. The card needs the feature `timelineSemaphore`.
  The function also works after the end of the card, so it calls the driver with no word about the device to the door.
  """
  def stuck(s) do
    {:VK_SUCCESS, [semaphore]} = Vk.vkCreateSemaphore(s.device, %{pNext: [VkSemaphoreTypeCreateInfo: %{semaphoreType: :VK_SEMAPHORE_TYPE_TIMELINE}]}, nil, :out)
    {:VK_SUCCESS, []} = Vk.vkQueueSubmit2(s.uploads, 1, [%{pWaitSemaphoreInfos: [%{semaphore: semaphore, value: 1, stageMask: [:VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT]}]}], 0)
    f = Call.address(:vkSignalSemaphore)
    {[{_, _, at}], bytes, places, _} = Call.pack([{:vkSignalSemaphore, [s.device, %{semaphore: semaphore, value: 1}]}])
    fn -> {<<0::64>>, _} = Door.play(<<f::little-64, 2::little-32, at::little-32>>, bytes, places); :ok end
  end

  @doc "The next frame of the window of `Vole` finds that the card is lost."
  def lose, do: :ok = Door.test_lost(:ets.lookup_element(Vole, :window, 2))

  @doc "The card that `Vole.open/1` takes, or nil."
  def card(instance) do
    with {:ok, c} <- Vole.Screen.card(instance), do: c.card, else: ({:error, why} -> IO.puts(why); nil)
  end

  # One time, while this file loads: the end of the instance leaves addresses that nobody can use.
  def look do
    has = cond do
      :os.type() not in [{:win32, :nt}, {:unix, :linux}] -> say("they need Windows or Linux")
      Door.library() == 0 -> say("this PC has no Vulkan")
      true ->
        Call.bind()
        case Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}}, nil, :out) do
          {:VK_SUCCESS, [instance]} ->
            Call.bind(instance)
            card = card(instance)
            has = if card, do: has(card), else: say("no card has what Vole needs")
            Vk.vkDestroyInstance(instance, nil)
            has
          {error, _} -> say("Vulkan does not start: #{error}")
        end
    end
    :persistent_term.put(__MODULE__, has)
  end
  defp has(card) do
    {:VK_SUCCESS, [_, found]} = Vk.vkEnumerateDeviceExtensionProperties(card, nil, :out, {:out, 1000})
    {nil, [all]} = Vk.vkGetPhysicalDeviceFeatures2(card, {:one, %{pNext: for(v <- 11..14, do: {:"VkPhysicalDeviceVulkan#{v}Features", %{}})}})
    {nil, [%{properties: %{deviceType: type}}]} = Vk.vkGetPhysicalDeviceProperties2(card, {:one, %{}})
    if(type == :VK_PHYSICAL_DEVICE_TYPE_CPU, do: [], else: ["hardware"]) ++ for(e <- found, do: e.extensionName) ++ for(set <- [all.features | Keyword.values(all.pNext)], {f, true} <- set, do: to_string(f))
  end
end

Vole.TestSetup.look()
