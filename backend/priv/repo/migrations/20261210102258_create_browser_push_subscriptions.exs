defmodule FoodStreet.Repo.Migrations.CreateBrowserPushSubscriptions do
  use Ecto.Migration

  def change do
    create table(:browser_push_subscriptions, primary_key: false) do
      add :fcm_token, :string, size: 1024, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      timestamps(type: :utc_datetime)
    end

    create index(:browser_push_subscriptions, [:user_id])
  end
end
