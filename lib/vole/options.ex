defmodule Vole.Options do
  @moduledoc false

  # As `Keyword.validate!/2`, with a sentence for each mistake. No value stands in it, because it can be a password or a whole font.
  def check!(opts, allowed) do
    with {:ok, all} <- list(opts) && Keyword.validate(opts, allowed) do
      all
    else
      nil -> raise ArgumentError, "the options are a list such as #{example(allowed)}, and not #{inspect(opts, limit: 3, printable_limit: 40)}"
      {:error, wrong} ->
        names = Enum.map(allowed, &if(is_tuple(&1), do: elem(&1, 0), else: &1))
        case Enum.uniq(wrong) -- names do
          [] -> raise ArgumentError, "the option #{hd(wrong)}: stands more than one time"
          _ when names == [] -> raise ArgumentError, "unknown keys #{inspect(Enum.uniq(wrong))}: there are no options here"
          keys -> raise ArgumentError, "unknown keys #{inspect(keys)}, the allowed keys are: #{inspect(names, limit: :infinity)}"
        end
    end
  end

  @doc "Takes an option out, as `Keyword.pop/3`."
  def pop!(opts, key, default) do
    opts = list!(opts, key)
    match?([_, _ | _], Keyword.get_values(opts, key)) && raise ArgumentError, "the option #{key}: stands more than one time"
    Keyword.pop(opts, key, default)
  end
  def list!(opts, key), do: if(list(opts), do: opts, else: check!(opts, [key]))

  @doc "A list to its end. `what` is the start of the sentence when it is none."
  def proper!(all, what), do: if(is_list(all) and not List.improper?(all), do: all, else: raise(ArgumentError, "#{what}, and not #{inspect(all, limit: 3, printable_limit: 40)}"))

  # An improper list is no list of options.
  defp list([{key, _} | rest]) when is_atom(key), do: list(rest)
  defp list(rest), do: if(rest == [], do: true)

  defp example([]), do: "[]"
  defp example([{key, _} | _]), do: "[#{key}: ...]"
  defp example([key | _]), do: "[#{key}: ...]"
end
