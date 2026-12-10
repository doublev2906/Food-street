defmodule FoodStreet.BrowserPush.Subscription do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:fcm_token, :string, autogenerate: false, redact: true}
  @foreign_key_type :binary_id
  schema "browser_push_subscriptions" do
    belongs_to :user, FoodStreet.Accounts.User
    timestamps(type: :utc_datetime)
  end

  def changeset(subscription, token) do
    subscription
    |> cast(%{fcm_token: token}, [:fcm_token])
    |> validate_required([:user_id, :fcm_token])
    |> validate_length(:fcm_token, max: 1024)
    |> validate_format(:fcm_token, ~r/\A[A-Za-z0-9_:.\-]+\z/)
    |> foreign_key_constraint(:user_id)
  end
end
