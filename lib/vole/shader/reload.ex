defmodule Vole.Shader.Reload do
  @moduledoc false
  # Compiles modules of shaders again when their files changed, see `Vole.Shader.reload/1`.
  #
  # Each module keeps the MD5 of its file and the versions of the modules that it uses (`source/2`). Its own version comes from both.
  # So a module is old when its file changed, or when a module that it uses has another version now.

  @doc "What a module keeps, for `__shader__(:source)`. Without a file, `md5` is nil."
  def source(file, used) do
    md5 = with({:ok, text} <- File.read(file), do: :erlang.md5(text), else: (_ -> nil))
    uses = for m <- Enum.sort(used), do: {m, m.__shader__(:source).version}
    %{md5: md5, uses: uses, version: :erlang.md5(:erlang.term_to_binary({md5, uses}))}
  end

  def reload(modules) do
    for m <- Vole.Options.proper!(modules, "reload takes a list of modules"), do: is_atom(m) and Code.ensure_loaded?(m) and function_exported?(m, :__shader__, 1) || raise(ArgumentError, "#{inspect(m)} has no shaders")
    for m <- modules, m.__shader__(:source).md5 == nil, do: throw({:error, "#{inspect(m)} did not come from a file"})
    # One reload at a time, because the option belongs to the whole compiler.
    :global.trans({__MODULE__, self()}, fn ->
      quiet = Code.get_compiler_option(:ignore_module_conflict)
      Code.put_compiler_option(:ignore_module_conflict, true)
      try do
        renew(modules, %{})
      after
        Code.put_compiler_option(:ignore_module_conflict, quiet)
      end
    end, [node()])
  catch
    {:error, _} = e -> e
  end

  # One file after the other, and first what others use. `before` has the shaders of the modules that are new now.
  defp renew(modules, before) do
    all = Enum.reduce(modules, [], &order/2) |> Enum.reverse()
    case Enum.find(all, &old?/1) do
      nil when before == %{} -> :unchanged
      nil -> {:ok, for({{m, name}, code} <- shaders(all), before[m] != nil and before[m][{m, name}] != code, do: {m, name}) |> Enum.sort()}
      old ->
        file = file(old)
        codes = for m <- all, file(m) == file, into: %{}, do: {m, shaders([m])}
        old in compile(file) or throw({:error, "#{file} has no module #{inspect(old)} any more"})
        renew(modules, Map.merge(codes, before))
    end
  end
  # A module stands behind the ones that it uses. The list is built from its end.
  defp order(m, list), do: if(m in list, do: list, else: [m | Enum.reduce(m.__shader__(:source).uses, list, fn {u, _}, l -> order(u, l) end)])
  defp shaders(modules), do: for(m <- modules, m.__shader__(:kind) == :module, name <- m.__shader__(:shaders), into: %{}, do: {{m, name}, m.__shader__({:shader, name}).code})
  defp file(m), do: to_string(m.module_info(:compile)[:source])

  defp old?(m) do
    source = m.__shader__(:source)
    Enum.any?(source.uses, fn {u, version} -> u.__shader__(:source).version != version end) or
      (source.md5 != nil and case File.read(file(m)) do
        {:ok, text} -> :erlang.md5(text) != source.md5
        {:error, why} -> throw({:error, "#{file(m)} of #{inspect(m)}: #{:file.format_error(why)}"})
      end)
  end

  # The new modules of the file. The old ones stay when there is a mistake.
  defp compile(file) do
    binaries = for m <- loaded(file), do: {m, binary(m) || throw({:error, "#{inspect(m)} has no compiled file. Vole.Shader.reload/1 needs modules that Mix compiled"})}
    {made, said} = Code.with_diagnostics([log: false], fn ->
      try do
        Code.compile_file(file)
      rescue
        e ->
          # Elixir takes a module away when its new code has a mistake, and the ones before it are new already.
          for m <- loaded(file), not List.keymember?(binaries, m, 0), do: (:code.purge(m); :code.delete(m))
          for {m, binary} <- binaries, do: (:code.purge(m); {:module, _} = :code.load_binary(m, to_charlist(file), binary))
          {:error, Exception.message(e)}
      end
    end)
    # Elixir says its own mistakes one by one, and then raises only that there were some.
    with {:error, text} <- made do
      errors = for %{severity: :error} = d <- said, do: "#{d.file}:#{with({line, _} <- d.position, do: line)}: #{d.message}"
      throw({:error, if(errors == [], do: text, else: Enum.join(errors, "\n"))})
    end
    for {m, binary} <- made, do: (:persistent_term.put({__MODULE__, m}, binary); m)
  end
  # The compiler of Elixir has modules of its own for a file.
  defp loaded(file), do: for({m, _} <- :code.all_loaded(), file(m) == file, not String.starts_with?(to_string(m), "elixir_compiler"), do: m)
  # The bytes of the module that runs now: from the last reload, or from the disk.
  defp binary(m) do
    disk = with({_, binary, _} <- :code.get_object_code(m), do: binary, else: (_ -> nil))
    Enum.find([:persistent_term.get({__MODULE__, m}, nil), disk], &(&1 != nil and :beam_lib.md5(&1) == {:ok, {m, m.module_info(:md5)}}))
  end
end
