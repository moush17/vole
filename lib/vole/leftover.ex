defmodule Vole.Leftover do
  @moduledoc false
  # Ends the card that a `Vole` left which crashed or was killed, with all that is on it. The door knows what is there (`door/src/cards.h`), so this needs nothing of the old process.
  # The next `Vole` does it before it closes the old windows, because a surface must end before its window. This process does it for a `Vole` that does not come again.
  # Both can do it at the same time: the second one waits for the first one. When it takes too long, only the next `Vole` leaves the card, because it also knows the windows.
  use GenServer, shutdown: 35_000
  alias Vole.Vk.Door
  @patience 30_000
  # Longer than that of the next `Vole`, which says it then, and shorter than `shutdown`.
  @longer 34_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The card that the calling process opens next ends with it."
  def own do
    :ok = Door.card_own(Door.library())
    GenServer.cast(__MODULE__, {:watch, self()})
  end

  @doc "A process that helps `owner` with its card calls this first. It exits when the card is gone, because its numbers can belong to a new one."
  def use(owner) do
    Door.card_use(owner)
  rescue
    ArgumentError -> exit(:shutdown)
  end

  @doc """
  Ends the cards of all processes that are dead, and gives back those of them whose cards are still there after `patience` ms. For each one a new process does it, because a call
  of a driver that hangs never comes back.
  """
  def finish_dead(patience \\ @patience) do
    until = now() + patience
    owners = Door.card_left()
    for {owner, helper} <- for(owner <- owners, do: {owner, helper(owner)}), do: finished(owner, helper, until)
    left = Door.card_left()
    Enum.filter(owners, &(&1 in left))
  end
  defp helper(owner), do: spawn_monitor(fn -> finish(owner, :infinity); told() end)
  defp finished(owner, {pid, ref}, until) do
    receive do
      # Somebody killed the helper, so another one goes on. It waits for the call that the first one was in.
      {:DOWN, ^ref, _, _, :killed} -> if(now() < until, do: (Process.sleep(5); finished(owner, helper(owner), until)))
      {:DOWN, ^ref, _, _, _} -> :ok
    after
      max(until - now(), 0) -> Process.demonitor(ref, [:flush]); Process.exit(pid, :kill)
    end
  end
  # What the validation layer said about the end.
  defp told, do: (receive do {:vulkan, _, _, _, _} = m -> handle_info(m, nil); told() after 0 -> :ok end)

  @doc "Gives up the cards of these processes, which `finish_dead/1` gave back. True when one was still there. Then their windows must stay open, because a call can still use them."
  def leave(owners) do
    left = Enum.filter(owners, &Door.card_leave/1)
    if left != [], do: :logger.error("the old card did not end, because a call of the driver or a wait of the program does not come back. The memory of the card and its windows stay, and Vole opens a new card")
    left != []
  end

  @doc """
  Ends the cards of a process that is dead, or of the caller. The processes that still use them are killed.
  It takes as long as a call that runs. After 30 s it raises, because nobody can free what a call still uses. With `:infinity`, which is more than each number, it does not.
  """
  def finish(owner, until \\ now() + @patience, said \\ false) do
    case Door.card_end(owner) do
      done when done in [:ok, :left] -> done
      {:users, pids} ->
        all = for pid <- pids, do: (ref = Process.monitor(pid); Process.exit(pid, :kill); ref)
        for ref <- all, do: (receive do {:DOWN, ^ref, _, _, _} -> :ok end)
        finish(owner, until, said)
      {:busy, step} ->
        now() < until || raise "the old card did not end in 30 s, it waits in the step #{step}"
        if(step == :another_end, do: Process.sleep(5), else: said || :logger.warning("the old card does not end yet, it waits in the step #{step}"))
        finish(owner, until, said or step != :another_end)
    end
  end
  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    # After a crash of this process there can be a `Vole`. Without one, `:DOWN` comes at once.
    Process.monitor(Vole)
    {:ok, nil}
  end
  @impl true
  def handle_cast({:watch, pid}, st), do: (Process.monitor(pid); {:noreply, st})
  @impl true
  def handle_info({:DOWN, _, _, _, _}, st), do: (tried(); {:noreply, st})
  def handle_info({:vulkan, _, _, id, text}, st), do: (:logger.error("Vulkan's test layer: #{id} #{text}"); {:noreply, st})
  def handle_info(_, st), do: {:noreply, st}
  @impl true
  def terminate(_, _), do: tried()

  defp tried, do: if(finish_dead(@longer) != [], do: :logger.error("the old card did not end in #{div(@longer, 1000)} s. The next Vole tries it again"))
end
