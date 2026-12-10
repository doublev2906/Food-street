defmodule FoodStreet.Repo.Migrations.CreateBrowserPushDispatches do
  use Ecto.Migration

  def change do
    create table(:browser_push_dispatches, primary_key: false) do
      add :event_key, :text, primary_key: true
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
