# Reads the protocol files of Wayland and writes door/src/protocols.h: the numbers of the requests and events that the door uses, and the tables for libwayland.
# Run in the project folder: elixir gen/wayland.exs
# So the build needs neither wayland-scanner nor the headers of Wayland.
defmodule Gen.Wayland do
  # The door uses the ones of the first lines itself. The others are for Elixir (`Vole.Vk.Door.wayland/4`), and a new one needs only its name here.
  @used ~w(wl_display wl_registry wl_callback wl_compositor wl_surface wl_seat wl_pointer wl_keyboard wl_touch xdg_wm_base xdg_positioner xdg_surface xdg_toplevel xdg_popup
           zxdg_decoration_manager_v1 zxdg_toplevel_decoration_v1 wp_viewporter wp_viewport wp_fractional_scale_manager_v1 wp_fractional_scale_v1
           wp_cursor_shape_manager_v1 wp_cursor_shape_device_v1 zwp_relative_pointer_manager_v1 zwp_relative_pointer_v1 zwp_pointer_constraints_v1 zwp_locked_pointer_v1
           wl_shm wl_shm_pool wl_buffer wl_output wl_data_device_manager wl_data_device wl_data_offer wl_data_source wl_subcompositor wl_subsurface
           zwp_text_input_manager_v3 zwp_text_input_v3 xdg_activation_v1 xdg_activation_token_v1 xdg_toplevel_icon_manager_v1 xdg_toplevel_icon_v1)
  @letters %{"int" => "i", "uint" => "u", "fixed" => "f", "string" => "s", "object" => "o", "new_id" => "n", "array" => "a", "fd" => "h"}

  def main do
    all = for f <- Path.wildcard("registry/wayland/*.xml"), {root, _} = :xmerl_scan.file(String.to_charlist(f), quiet: true), i <- kids(root, :interface), into: %{}, do: {attr(i, :name), i}
    File.write!("door/src/protocols.h", ["""
    // Made by gen/wayland.exs from registry/wayland. Do not change it by hand.
    // The tables have the layout of `wl_interface` and `wl_message` in wayland-util.h. Include it in one place only.
    #pragma once
    #include <cstdint>

    struct Message {
        const char* name;
        const char* signature;
        const void* const* types;
    };
    struct Interface {
        const char* name;
        int version;
        int request_count;
        const Message* requests;
        int event_count;
        const Message* events;
        /// The library does not know this one: a bit for each request that ends its object.
        uint32_t last;
    };
    /// The interface of each argument that is an object, and null for all others. The number of a request or an event is its place in the list.
    template <const Interface*... T> constexpr const void* types[sizeof...(T) + 1]{T...};

    #{for name <- @used, do: "namespace #{name} { extern const Interface interface; }\n"}
    """, for(name <- @used, do: interface(name, Map.fetch!(all, name))), """
    constexpr const Interface* interfaces[]{#{Enum.map_join(@used, ", ", &"&#{&1}::interface")}};
    """])
  end

  defp interface(name, i) do
    [requests, events] = for kind <- [:request, :event], do: kids(i, kind)
    last = for({r, n} <- Enum.with_index(requests), attr(r, :type) == "destructor", do: Bitwise.bsl(1, n)) |> Enum.sum()
    list = fn m -> Enum.map_join(m, ", ", &attr(&1, :name)) end
    table = fn m -> if(m == [], do: "{}", else: "{#{Enum.map_join(m, ", ", &~s({"#{attr(&1, :name)}", "#{signature(&1)}", types<#{types(&1)}>}))}}") end
    """
    namespace #{name} {
    struct request { enum : uint32_t { #{list.(requests)} }; };
    struct event { enum : uint32_t { #{list.(events)} }; };
    inline constexpr Message requests[#{max(length(requests), 1)}]#{table.(requests)};
    inline constexpr Message events[#{max(length(events), 1)}]#{table.(events)};
    constexpr Interface interface{"#{name}", #{attr(i, :version)}, #{length(requests)}, requests, #{length(events)}, events, #{last}};
    } // namespace #{name}
    """
  end

  # As wayland-scanner writes it: first the version that brought the message, and "?" before an argument that can be nothing.
  defp signature(m) do
    since = attr(m, :since)
    if(since in [nil, "1"], do: "", else: since) <> Enum.map_join(kids(m, :arg), fn a ->
      new_any = attr(a, :type) == "new_id" and attr(a, :interface) == nil
      if(attr(a, :"allow-null") == "true", do: "?", else: "") <> if(new_any, do: "su", else: "") <> @letters[attr(a, :type)]
    end)
  end

  defp types(m) do
    Enum.map_join(kids(m, :arg), ", ", fn a ->
      cond do
        attr(a, :type) == "new_id" and attr(a, :interface) == nil -> "nullptr, nullptr, nullptr"
        attr(a, :interface) in @used -> "&#{attr(a, :interface)}::interface"
        # The library reads the interface of an object that an event makes.
        elem(m, 1) == :event and attr(a, :type) == "new_id" -> raise "the event #{attr(m, :name)} makes a #{attr(a, :interface)}, so @used must have it too"
        true -> "nullptr"
      end
    end)
  end

  # The records of xmerl: the attributes are at 7, the content at 8, and the value of an attribute at 8.
  defp kids(e, name), do: for(k <- elem(e, 8), elem(k, 0) == :xmlElement, elem(k, 1) == name, do: k)
  defp attr(e, name), do: Enum.find_value(elem(e, 7), &(elem(&1, 1) == name && to_string(elem(&1, 8))))
end
Gen.Wayland.main()
