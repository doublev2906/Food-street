defmodule FoodStreet.SharedPages.ObjectCatalog do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias FoodStreet.{Repo, SharedPages}
  alias FoodStreet.SharedPages.ObjectStore

  @primary_key {:path, :string, autogenerate: false}
  schema "shared_page_objects" do
    field :parent, :string
    field :object_key, Ecto.UUID
    field :size, :integer, default: 0
    timestamps(type: :utc_datetime, inserted_at: false)
  end

  def list(path) do
    with :ok <- ensure_dir(path) do
      {:ok,
       Repo.all(from page in __MODULE__, where: page.parent == ^path) |> Enum.map(&metadata/1)}
    end
  end

  def entry(path) do
    case Repo.get(__MODULE__, path) do
      nil -> :error
      row -> {:ok, metadata(row)}
    end
  end

  def read(path) do
    case Repo.get(__MODULE__, path) do
      %__MODULE__{object_key: key} when is_binary(key) ->
        with {:ok, bytes} <- ObjectStore.get(key), do: {:ok, {:body, bytes}}

      _ ->
        {:error, :not_found}
    end
  end

  def create_folder(parent, name) do
    mutate(fn ->
      path = join(parent, name)

      with :ok <- ensure_dir(parent), :ok <- available_path(path) do
        {:ok, %__MODULE__{path: path, parent: parent} |> Repo.insert!() |> metadata()}
      end
    end)
  end

  def save(parent, name, bytes, overwrite?) do
    path = join(parent, name)

    result =
      mutate(fn ->
        previous = Repo.get(__MODULE__, path)

        with :ok <- ensure_dir(parent), :ok <- writable(previous, overwrite?) do
          key = Ecto.UUID.generate()

          with :ok <- ObjectStore.put(key, bytes) do
            row =
              if previous do
                previous
                |> Ecto.Changeset.change(object_key: key, size: byte_size(bytes))
                |> Repo.update!()
              else
                %__MODULE__{path: path, parent: parent, object_key: key, size: byte_size(bytes)}
                |> Repo.insert!()
              end

            {:ok,
             {Map.put(metadata(row), :replaced, previous != nil), previous && previous.object_key}}
          end
        end
      end)

    with {:ok, {entry, old_key}} <- result do
      if old_key, do: ObjectStore.delete(old_key)
      {:ok, entry}
    end
  end

  def rename(path, target_name) do
    mutate(fn ->
      with %__MODULE__{} = row <- Repo.get(__MODULE__, path),
           {:ok, name} <- target_name.(file_type(row)) do
        destination = join(row.parent, name)

        cond do
          path == destination ->
            {:ok, metadata(row)}

          Repo.exists?(tree(destination)) ->
            {:error, :already_exists}

          true ->
            from(row in tree(path),
              update: [
                set: [
                  path:
                    fragment(
                      "? || substr(?, length(?) + 1)",
                      type(^destination, :string),
                      row.path,
                      type(^path, :string)
                    ),
                  parent:
                    fragment(
                      "CASE WHEN ? = ? THEN ? ELSE ? || substr(?, length(?) + 1) END",
                      row.path,
                      type(^path, :string),
                      row.parent,
                      type(^destination, :string),
                      row.parent,
                      type(^path, :string)
                    )
                ]
              ]
            )
            |> Repo.update_all([])

            SharedPages.move_states(file_type(row), path, destination)
            entry(destination)
        end
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def delete(path) do
    result =
      mutate(fn ->
        case Repo.get(__MODULE__, path) do
          nil ->
            {:error, :not_found}

          row ->
            {_count, keys} = Repo.delete_all(from page in tree(path), select: page.object_key)
            SharedPages.delete_states(file_type(row), path)
            {:ok, Enum.reject(keys, &is_nil/1)}
        end
      end)

    with {:ok, keys} <- result do
      Enum.each(keys, &ObjectStore.delete/1)
    end
  end

  # Directories are virtual. Serialize mutations so a concurrent upload cannot recreate a
  # path inside a deleted/renamed directory. Reads do not take this lock.
  defp mutate(fun) do
    Repo.transact(
      fn ->
        Repo.query!("LOCK TABLE shared_page_objects IN SHARE ROW EXCLUSIVE MODE")
        fun.()
      end,
      timeout: 25_000
    )
  end

  defp tree(path) do
    prefix = SharedPages.like_prefix(path)
    from page in __MODULE__, where: page.path == ^path or like(page.path, ^prefix)
  end

  defp ensure_dir(""), do: :ok

  defp ensure_dir(path) do
    case Repo.get(__MODULE__, path) do
      %__MODULE__{object_key: nil} -> :ok
      _ -> {:error, :not_found}
    end
  end

  defp available_path(path) do
    if Repo.get(__MODULE__, path), do: {:error, :already_exists}, else: :ok
  end

  defp writable(nil, _overwrite?), do: :ok
  defp writable(%__MODULE__{object_key: key}, true) when is_binary(key), do: :ok
  defp writable(_, _overwrite?), do: {:error, :already_exists}

  defp metadata(row) do
    type = if row.object_key, do: :file, else: :folder

    %{
      name: Path.basename(row.path),
      path: row.path,
      type: type,
      size: row.size,
      updated_at: DateTime.to_iso8601(row.updated_at),
      url: SharedPages.url_for(row.path, type)
    }
  end

  defp file_type(%__MODULE__{object_key: nil}), do: :directory
  defp file_type(%__MODULE__{}), do: :regular

  defp join("", name), do: name
  defp join(parent, name), do: parent <> "/" <> name
end
