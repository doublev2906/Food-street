defmodule FoodStreet.SharedPages do
  @moduledoc """
  Trang HTML chia sẻ: file nằm trong folder `share/` (root repo, có thể chia thư mục con)
  và được backend serve ở `/share/<đường dẫn>` — phải đăng nhập, xem
  `FoodStreetWeb.ShareController`.

  Có 2 đường đưa file lên server:
    * Admin upload qua UI (module này ghi file vào `share_dir`).
    * `make share` dưới máy dev (rsync thẳng folder `share/` lên server).

  Dữ liệu người xem nhập trên trang (input, select, localStorage giả…) lưu trong bảng
  `shared_page_states`, dùng chung cho mọi người, giữ nguyên khi ghi đè file.

  Folder gốc cấu hình qua `config :food_street, :share_dir` (prod: env `SHARE_DIR`).
  Khi bật Neon Object Storage, nội dung upload nằm trong bucket riêng và đường dẫn
  nằm trong Postgres, thay cho folder trên đĩa.
  """

  import Ecto.Query

  alias FoodStreet.Repo
  alias FoodStreet.SharedPages.{ObjectCatalog, ObjectStore, State}

  @allowed_exts ~w(.html .htm)
  @max_bytes 20 * 1024 * 1024
  @max_name_length 100

  @type entry :: %{
          name: String.t(),
          path: String.t(),
          type: :file | :folder,
          size: non_neg_integer(),
          updated_at: String.t(),
          url: String.t()
        }

  def max_bytes, do: @max_bytes
  def allowed_exts, do: @allowed_exts

  def dir, do: Application.fetch_env!(:food_street, :share_dir)

  # ---------------------------------------------------------------------------
  # Đường dẫn
  # ---------------------------------------------------------------------------

  @doc """
  Chuẩn hoá đường dẫn tương đối (chuỗi `a/b/c.html` hoặc list segment) và trả về đường
  dẫn tuyệt đối trong folder chia sẻ. Chặn `..`, file ẩn, ký tự lạ → `{:error, :not_found}`.
  """
  @spec resolve(String.t() | [String.t()] | nil) ::
          {:ok, %{rel: String.t(), abs: String.t()}} | {:error, :not_found}
  def resolve(nil), do: resolve("")
  def resolve(rel) when is_binary(rel), do: rel |> String.split("/", trim: true) |> resolve()

  def resolve(segments) when is_list(segments) do
    segments = Enum.reject(segments, &(&1 == ""))

    if Enum.all?(segments, &plain_segment?/1) do
      rel = Enum.join(segments, "/")
      {:ok, %{rel: rel, abs: Path.join([dir() | segments])}}
    else
      {:error, :not_found}
    end
  end

  @doc "URL xem (`/share/...`) cho đường dẫn tương đối; thư mục có `/` ở cuối."
  def url_for(rel, type \\ :file) do
    encoded = rel |> String.split("/", trim: true) |> Enum.map_join("/", &encode_segment/1)
    suffix = if type == :folder and encoded != "", do: "/", else: ""
    "/share/" <> encoded <> suffix
  end

  defp encode_segment(seg), do: URI.encode(seg, &URI.char_unreserved?/1)

  # ---------------------------------------------------------------------------
  # Liệt kê / tạo thư mục / upload / xoá
  # ---------------------------------------------------------------------------

  @doc "Nội dung 1 thư mục: thư mục con (A→Z) + file (mới sửa trước), bỏ file ẩn."
  @spec list(String.t() | nil) ::
          {:ok, %{dir: String.t(), folders: [entry()], files: [entry()]}} | {:error, :not_found}
  def list(dir_rel \\ "") do
    with {:ok, %{rel: rel, abs: abs}} <- resolve(dir_rel),
         {:ok, entries} <- list_entries(rel, abs) do
      {folders, files} = Enum.split_with(entries, &(&1.type == :folder))

      {:ok,
       %{
         dir: rel,
         folders: Enum.sort_by(folders, & &1.name),
         files: Enum.sort_by(files, & &1.updated_at, :desc)
       }}
    end
  end

  defp list_entries(rel, abs) do
    if ObjectStore.enabled?() do
      ObjectCatalog.list(rel)
    else
      with {:ok, names} <- ls(abs, rel) do
        entries =
          for name <- names,
              plain_segment?(name),
              {:ok, entry} <- [local_entry(join(rel, name), Path.join(abs, name))],
              do: entry

        {:ok, entries}
      end
    end
  end

  # Thư mục gốc chưa tồn tại (chưa ai upload) coi như rỗng.
  defp ls(abs, rel) do
    case File.ls(abs) do
      {:ok, names} -> {:ok, names}
      {:error, :enoent} when rel == "" -> {:ok, []}
      _ -> {:error, :not_found}
    end
  end

  @doc "Thông tin 1 file / thư mục theo đường dẫn tương đối."
  @spec entry(String.t()) :: {:ok, entry()} | :error
  def entry(rel) do
    case resolve(rel) do
      {:ok, %{rel: rel, abs: abs}} ->
        if ObjectStore.enabled?(), do: ObjectCatalog.entry(rel), else: local_entry(rel, abs)

      _ ->
        :error
    end
  end

  defp local_entry(rel, abs) do
    with {:ok, %File.Stat{type: type, size: size, mtime: mtime}}
         when type in [:regular, :directory] <-
           File.stat(abs, time: :posix) do
      type = if type == :directory, do: :folder, else: :file

      {:ok,
       %{
         name: Path.basename(rel),
         path: rel,
         type: type,
         size: if(type == :folder, do: 0, else: size),
         updated_at: mtime |> DateTime.from_unix!() |> DateTime.to_iso8601(),
         url: url_for(rel, type)
       }}
    else
      _ -> :error
    end
  end

  @doc false
  def read(rel) do
    with {:ok, %{rel: rel, abs: abs}} <- resolve(rel) do
      cond do
        ObjectStore.enabled?() -> ObjectCatalog.read(rel)
        File.regular?(abs) -> {:ok, {:file, abs}}
        true -> {:error, :not_found}
      end
    end
  end

  @doc "Tạo thư mục con (tên được chuẩn hoá như tên file)."
  @spec create_folder(String.t() | nil, String.t() | nil) :: {:ok, entry()} | {:error, atom()}
  def create_folder(parent_rel, name) do
    with {:ok, %{rel: parent, abs: parent_abs}} <- resolve(parent_rel),
         {:ok, folder} <- sanitize_folder_name(name) do
      if ObjectStore.enabled?() do
        ObjectCatalog.create_folder(parent, folder)
      else
        create_local_folder(parent, parent_abs, folder)
      end
    end
  end

  defp create_local_folder(parent, parent_abs, folder) do
    abs = Path.join(parent_abs, folder)

    with :ok <- ensure_dir(parent_abs, parent) do
      case File.mkdir(abs) do
        :ok ->
          inherit_owner(abs)
          local_entry(join(parent, folder), abs)

        {:error, :eexist} ->
          {:error, :already_exists}

        {:error, _} ->
          {:error, :write_failed}
      end
    end
  end

  @doc """
  Lưu 1 file upload vào thư mục `dir_rel`. Tên file được chuẩn hoá (bỏ dấu, chữ thường,
  chỉ giữ `a-z0-9._-`). Trùng tên: mặc định báo `:already_exists`, `overwrite: true` thì
  ghi đè (dữ liệu người xem đã nhập trên trang vẫn được giữ).
  """
  @spec save(Plug.Upload.t(), String.t() | nil, keyword()) :: {:ok, map()} | {:error, atom()}
  def save(%Plug.Upload{path: tmp_path, filename: filename}, dir_rel \\ "", opts \\ []) do
    with {:ok, %{rel: rel, abs: dir_abs}} <- resolve(dir_rel),
         {:ok, name} <- sanitize_name(filename),
         {:ok, %File.Stat{size: size}} <- File.stat(tmp_path),
         :ok <- check_size(size) do
      overwrite? = Keyword.get(opts, :overwrite, false)

      if ObjectStore.enabled?() do
        with {:ok, bytes} <- File.read(tmp_path),
             :ok <- check_size(byte_size(bytes)) do
          ObjectCatalog.save(rel, name, bytes, overwrite?)
        end
      else
        save_local(tmp_path, rel, dir_abs, name, overwrite?)
      end
    end
  end

  defp save_local(tmp_path, rel, dir_abs, name, overwrite?) do
    with :ok <- ensure_dir(dir_abs, rel) do
      dest = Path.join(dir_abs, name)
      replaced? = File.exists?(dest)

      if replaced? and not overwrite? do
        {:error, :already_exists}
      else
        write(tmp_path, dest, join(rel, name), replaced?)
      end
    end
  end

  # Ghi ra file tạm (ẩn) rồi rename để không bao giờ serve file ghi dở.
  defp write(tmp_path, dest, rel, replaced?) do
    tmp_dest =
      Path.join(Path.dirname(dest), ".upload-#{System.unique_integer([:positive])}")

    with :ok <- File.cp(tmp_path, tmp_dest),
         :ok <- File.chmod(tmp_dest, 0o644),
         _ <- inherit_owner(tmp_dest),
         :ok <- File.rename(tmp_dest, dest),
         {:ok, e} <- entry(rel) do
      {:ok, Map.put(e, :replaced, replaced?)}
    else
      _ ->
        File.rm(tmp_dest)
        {:error, :write_failed}
    end
  end

  @doc """
  Đổi tên 1 file HTML hoặc 1 thư mục, giữ nguyên vị trí. Tên mới chuẩn hoá như lúc upload /
  tạo thư mục; file không gõ đuôi `.html`/`.htm` thì giữ đuôi cũ. Trùng tên → `:already_exists`
  (không ghi đè). Dữ liệu người xem đã nhập (của file, hoặc mọi trang trong thư mục) chuyển
  theo sang đường dẫn mới; link cũ thành 404.

      rename("bao-cao/q4.html", "Báo cáo quý 4")
      #=> {:ok, %{path: "bao-cao/bao-cao-quy-4.html", ...}}
  """
  @spec rename(String.t() | nil, String.t() | nil) :: {:ok, entry()} | {:error, atom()}
  def rename(rel, new_name) when is_binary(rel) and is_binary(new_name) do
    with {:ok, %{rel: rel, abs: abs}} when rel != "" <- resolve(rel) do
      if ObjectStore.enabled?() do
        ObjectCatalog.rename(rel, &rename_target(&1, rel, new_name))
      else
        rename_local(rel, abs, new_name)
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def rename(rel, _new_name) when is_binary(rel), do: {:error, :invalid_name}
  def rename(_rel, _new_name), do: {:error, :not_found}

  defp rename_local(rel, abs, new_name) do
    with {:ok, %File.Stat{type: type}} when type in [:regular, :directory] <- File.stat(abs),
         {:ok, name} <- rename_target(type, abs, new_name) do
      new_rel = rel |> String.split("/") |> Enum.drop(-1) |> Enum.join("/") |> join(name)
      dest = Path.join(Path.dirname(abs), name)

      cond do
        new_rel == rel -> with :error <- entry(rel), do: {:error, :not_found}
        # lstat: symlink (kể cả symlink hỏng) cũng tính là đã có tên đó.
        match?({:ok, _}, File.lstat(dest)) -> {:error, :already_exists}
        true -> move(type, abs, dest, rel, new_rel)
      end
    else
      {:error, reason} when reason in [:invalid_name, :invalid_extension] -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  defp rename_target(:directory, _abs, new_name), do: sanitize_folder_name(new_name)

  # Chỉ đổi tên trang HTML; file kèm theo (ảnh, css… rsync lên) đổi tên là vỡ trang.
  defp rename_target(:regular, abs, new_name) do
    old_ext = abs |> Path.extname() |> String.downcase()
    base = String.trim(new_name)
    # Tự so đuôi thay vì Path.extname: Path.extname(".html") == "" (coi là file ẩn) nên
    # gõ mỗi ".html" sẽ thành "html.html" thay vì báo tên rỗng.
    typed_ext = Enum.find(@allowed_exts, &String.ends_with?(String.downcase(base), &1))

    {stem, ext} =
      if typed_ext,
        do: {String.slice(base, 0, String.length(base) - String.length(typed_ext)), typed_ext},
        else: {base, old_ext}

    cond do
      old_ext not in @allowed_exts -> {:error, :invalid_extension}
      slugify(stem) == "" -> {:error, :invalid_name}
      true -> {:ok, slugify(stem) <> ext}
    end
  end

  # File.rename lỗi thì rollback: dữ liệu không trỏ sang đường dẫn không có file.
  defp move(type, abs, dest, rel, new_rel) do
    result =
      Repo.transaction(fn ->
        move_states(type, rel, new_rel)

        case File.rename(abs, dest) do
          :ok -> :ok
          {:error, _} -> Repo.rollback(:write_failed)
        end
      end)

    with {:ok, :ok} <- result,
         {:ok, e} <- entry(new_rel) do
      {:ok, e}
    else
      _ -> {:error, :write_failed}
    end
  end

  # Xoá trước dữ liệu sót ở đường dẫn đích (trang/thư mục cũ bị xoá ngoài app, vd rsync) để
  # không dính sang cái vừa đổi tên, rồi mới chuyển dữ liệu sang.
  @doc false
  def move_states(:regular, rel, new_rel) do
    Repo.delete_all(from s in State, where: s.page_path == ^new_rel)
    Repo.update_all(from(s in State, where: s.page_path == ^rel), set: [page_path: new_rel])
  end

  def move_states(:directory, rel, new_rel) do
    Repo.delete_all(from s in State, where: like(s.page_path, ^like_prefix(new_rel)))

    # length() tính theo ký tự ở phía DB, khớp substr (String.length đếm grapheme thì lệch).
    Repo.update_all(
      from(s in State,
        where: like(s.page_path, ^like_prefix(rel)),
        update: [
          set: [
            page_path:
              fragment(
                "? || substr(?, length(?) + 1)",
                type(^new_rel, :string),
                s.page_path,
                type(^rel, :string)
              )
          ]
        ]
      ),
      []
    )
  end

  # Mọi đường dẫn nằm trong thư mục `rel`; escape \ % _ để "a_b" không khớp nhầm "axb/...".
  @doc false
  def like_prefix(rel), do: String.replace(rel, ~r/[\\%_]/, "\\\\\\0") <> "/%"

  @doc "Xoá 1 file hoặc cả thư mục (kèm toàn bộ bên trong) + dữ liệu đã nhập trên các trang đó."
  @spec delete(String.t()) :: :ok | {:error, :not_found}
  def delete(rel) when is_binary(rel) do
    with {:ok, %{rel: rel, abs: abs}} when rel != "" <- resolve(rel) do
      if ObjectStore.enabled?() do
        ObjectCatalog.delete(rel)
      else
        delete_local(rel, abs)
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def delete(_), do: {:error, :not_found}

  defp delete_local(rel, abs) do
    case File.stat(abs) do
      {:ok, %File.Stat{type: :regular}} ->
        File.rm!(abs)
        delete_states(:regular, rel)

      {:ok, %File.Stat{type: :directory}} ->
        File.rm_rf!(abs)
        delete_states(:directory, rel)

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  def delete_states(:regular, rel) do
    Repo.delete_all(from s in State, where: s.page_path == ^rel)
    :ok
  end

  def delete_states(:directory, rel) do
    Repo.delete_all(from s in State, where: like(s.page_path, ^like_prefix(rel)))
    :ok
  end

  # ---------------------------------------------------------------------------
  # Dữ liệu người xem nhập trên trang (dùng chung)
  # ---------------------------------------------------------------------------

  @max_key_length 500
  @max_value_bytes 512 * 1024

  @doc "Đường dẫn còn là 1 file trong folder chia sẻ không (false nếu đã bị đổi tên / xoá)."
  @spec page?(String.t()) :: boolean()
  def page?(rel) when is_binary(rel) do
    match?({:ok, %{type: :file}}, entry(rel))
  end

  def page?(_), do: false

  @doc "Dữ liệu đã lưu của 1 trang (map key -> giá trị), chưa có thì `%{}`."
  @spec get_state(String.t()) :: map()
  def get_state(page_path) do
    Repo.one(from s in State, where: s.page_path == ^page_path, select: s.data) || %{}
  end

  @doc """
  Gộp `patch` vào dữ liệu của trang (atomic, ai lưu sau thì thắng theo từng key).
  Giá trị `nil` = xoá key đó.
  """
  @spec merge_state(String.t(), map(), binary() | nil) :: :ok | {:error, :invalid_patch}
  def merge_state(page_path, patch, user_id) when is_map(patch) and map_size(patch) > 0 do
    if Enum.all?(patch, &valid_pair?/1) do
      now = DateTime.utc_now(:second)
      initial = patch |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()

      Repo.insert!(
        %State{
          page_path: page_path,
          data: initial,
          updated_by_id: user_id,
          inserted_at: now,
          updated_at: now
        },
        conflict_target: :page_path,
        on_conflict:
          from(s in State,
            update: [
              set: [
                data: fragment("jsonb_strip_nulls(? || ?)", s.data, type(^patch, :map)),
                updated_by_id: ^user_id,
                updated_at: ^now
              ]
            ]
          )
      )

      :ok
    else
      {:error, :invalid_patch}
    end
  end

  def merge_state(_page_path, _patch, _user_id), do: {:error, :invalid_patch}

  defp valid_pair?({k, v}) when is_binary(k) and byte_size(k) <= @max_key_length do
    case v do
      nil -> true
      b when is_boolean(b) -> true
      s when is_binary(s) -> byte_size(s) <= @max_value_bytes
      l when is_list(l) -> Enum.all?(l, &(is_binary(&1) and byte_size(&1) <= @max_value_bytes))
      _ -> false
    end
  end

  defp valid_pair?(_), do: false

  # ---------------------------------------------------------------------------
  # Chuẩn hoá tên
  # ---------------------------------------------------------------------------

  @doc """
  Chuẩn hoá tên file upload thành tên an toàn cho URL.

      iex> FoodStreet.SharedPages.sanitize_name("Báo cáo tháng 11.HTML")
      {:ok, "bao-cao-thang-11.html"}
  """
  @spec sanitize_name(String.t() | nil) :: {:ok, String.t()} | {:error, :invalid_extension}
  def sanitize_name(filename) when is_binary(filename) do
    # Trình duyệt cũ có thể gửi kèm đường dẫn Windows (C:\fakepath\a.html).
    base = filename |> String.replace("\\", "/") |> Path.basename()
    ext = base |> Path.extname() |> String.downcase()

    if ext in @allowed_exts do
      stem = base |> Path.rootname() |> slugify()
      {:ok, if(stem == "", do: "page", else: stem) <> ext}
    else
      {:error, :invalid_extension}
    end
  end

  def sanitize_name(_), do: {:error, :invalid_extension}

  @doc """
  Chuẩn hoá tên thư mục.

      iex> FoodStreet.SharedPages.sanitize_folder_name("Báo cáo Q4")
      {:ok, "bao-cao-q4"}
  """
  @spec sanitize_folder_name(String.t() | nil) :: {:ok, String.t()} | {:error, :invalid_name}
  def sanitize_folder_name(name) when is_binary(name) do
    case slugify(name) do
      "" -> {:error, :invalid_name}
      slug -> {:ok, slug}
    end
  end

  def sanitize_folder_name(_), do: {:error, :invalid_name}

  defp slugify(str) do
    str
    |> String.replace(["đ", "Đ"], "d")
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9._-]+/, "-")
    |> String.replace(~r/-{2,}/, "-")
    |> String.slice(0, @max_name_length)
    # Bỏ dấu chấm/gạch ở đầu-cuối: tránh tạo file ẩn (.abc), "..", hoặc tên xấu.
    |> String.replace(~r/^[.-]+|[.-]+$/, "")
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp check_size(0), do: {:error, :empty_file}
  defp check_size(size) when size > @max_bytes, do: {:error, :file_too_large}
  defp check_size(_), do: :ok

  # Thư mục gốc tự tạo khi cần; thư mục con phải có sẵn (tạo qua create_folder).
  defp ensure_dir(abs, ""), do: File.mkdir_p(abs)

  defp ensure_dir(abs, _rel) do
    if File.dir?(abs), do: :ok, else: {:error, :not_found}
  end

  # Backend (Docker) chạy bằng root: file/thư mục mới cho cùng chủ với folder gốc share/
  # (user deploy trên host) để `make share` (rsync bằng user đó) vẫn ghi đè/ghi vào được.
  defp inherit_owner(path) do
    with {:ok, %File.Stat{uid: uid, gid: gid}} <- File.stat(dir()) do
      File.chown(path, uid)
      File.chgrp(path, gid)
    end

    :ok
  end

  defp join("", name), do: name
  defp join(rel, name), do: rel <> "/" <> name

  defp hidden?(name), do: String.starts_with?(name, ".")

  # 1 segment đường dẫn hợp lệ: không rỗng, không ẩn (".", "..", ".git"…), không chứa
  # dấu phân cách / ký tự NUL.
  defp plain_segment?(seg) do
    seg != "" and not hidden?(seg) and not String.contains?(seg, ["/", "\\", <<0>>])
  end
end
