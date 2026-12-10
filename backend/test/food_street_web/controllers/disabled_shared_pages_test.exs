defmodule FoodStreetWeb.DisabledSharedPagesTest do
  use FoodStreetWeb.ConnCase, async: false

  setup do
    key = :shared_pages_enabled
    previous = Application.fetch_env(:food_street, key)
    Application.put_env(:food_street, key, false)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:food_street, key, value)
        :error -> Application.delete_env(:food_street, key)
      end
    end)
  end

  test "share readers, autosave and admin uploads return 404", %{conn: conn} do
    assert response(get(conn, "/share/example.html"), 404) == ""
    assert response(post(conn, "/api/share_state", %{}), 404) == ""
    assert response(get(conn, "/api/admin/shared_pages"), 404) == ""
    assert response(post(conn, "/api/admin/shared_pages", %{}), 404) == ""
  end

  test "the health check remains available", %{conn: conn} do
    assert %{"status" => "ok"} = conn |> get("/api/health") |> json_response(200)
  end
end
