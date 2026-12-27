# No test talks to the desktop of the person. test/dbus_test.exs starts a bus of its own.
System.put_env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nowhere")
ExUnit.start()
