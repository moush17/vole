defmodule Vole.Helpers do
  @moduledoc false
  # The processes that help `Vole` and live on when it crashes. `Vole.open/1` starts this supervisor before `Vole`, and `Vole.close/0` ends it.
  use Supervisor, restart: :transient

  def start_link(_), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_), do: Supervisor.init([Vole.Leftover, {Vole.Dbus, name: Vole.Dbus, tell: [Vole.Screens, Vole.Access]}, {Vole.Clipboard, Vole}, {Vole.Screens, Vole}, {Vole.Access, Vole}], strategy: :one_for_one)
end
