defmodule FoodStreetWeb.BrowserPushController do
  use FoodStreetWeb, :controller
  alias FoodStreet.{BrowserPush, Guardian}

  def show(conn, _params), do: json(conn, %{enabled: BrowserPush.enabled?()})

  def create(conn, %{"fcm_token" => token}) when is_binary(token) do
    user = Guardian.Plug.current_resource(conn)

    if BrowserPush.enabled?() and user.active do
      case BrowserPush.subscribe(user.id, token) do
        {:ok, _} -> send_resp(conn, :no_content, "")
        {:error, _} -> invalid_token(conn)
      end
    else
      conn |> put_status(:service_unavailable) |> json(%{error: "push_unavailable"})
    end
  end

  def create(conn, _params), do: invalid_token(conn)

  def delete(conn, %{"fcm_token" => token}) when is_binary(token) and byte_size(token) <= 1024 do
    user = Guardian.Plug.current_resource(conn)
    :ok = BrowserPush.unsubscribe(user.id, token)
    send_resp(conn, :no_content, "")
  end

  def delete(conn, _params), do: invalid_token(conn)

  defp invalid_token(conn),
    do: conn |> put_status(:unprocessable_entity) |> json(%{error: "invalid_fcm_token"})
end
