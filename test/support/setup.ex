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

  @doc "The program `spirv-val` of the Vulkan SDK, that checks shaders: the file in `VOLE_SPIRV_VAL`, or the one on the PATH. Without it, nil."
  def validator do
    file = System.get_env("VOLE_SPIRV_VAL") || System.find_executable("spirv-val")
    if file && File.exists?(file), do: file, else: (IO.puts("skipped: the check of the shaders, because there is no spirv-val"); nil)
  end

  @doc "For the tag `skip:` of a test that needs the card with these extensions and features: false, or what is missing."
  def skip(needs \\ []) do
    case :persistent_term.get(__MODULE__) do
      why when is_binary(why) -> why
      has -> if (lacks = needs -- has) != [], do: say("this card has no #{Enum.join(lacks, ", ")}"), else: false
    end
  end
  defp say(why), do: (IO.puts("skipped: some tests, because #{why}"); why)

  @doc "The card that `Vole.open/1` takes, or nil."
  def card(instance) do
    with {:ok, c} <- Vole.Screen.card(instance), do: c.card, else: ({:error, why} -> IO.puts(why); nil)
  end

  # One time, while this file loads: the end of the instance leaves addresses that nobody can use.
  def look do
    has = cond do
      not match?({:win32, _}, :os.type()) -> say("they need Windows")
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
    for(e <- found, do: e.extensionName) ++ for(set <- [all.features | Keyword.values(all.pNext)], {f, true} <- set, do: to_string(f))
  end
end

Vole.TestSetup.look()
