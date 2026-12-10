defmodule FoodStreet.Repo.Migrations.CreateSharedPageObjects do
  use Ecto.Migration

  def change do
    create table(:shared_page_objects, primary_key: false) do
      add :path, :string, size: 2048, primary_key: true
      add :parent, :string, size: 2048, null: false
      add :object_key, :uuid
      add :size, :bigint, null: false, default: 0
      timestamps(type: :utc_datetime, inserted_at: false)
    end

    create index(:shared_page_objects, [:parent])
  end
end
