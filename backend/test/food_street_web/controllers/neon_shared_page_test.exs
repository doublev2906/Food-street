defmodule FoodStreetWeb.NeonSharedPageTest do
  use FoodStreetWeb.ConnCase, async: false

  alias FoodStreet.{Accounts, Guardian, SharedPages}
  alias FoodStreet.SharedPages.ObjectStore

  setup do
    key = :shared_page_object_storage
    previous = Application.get_env(:food_street, key)
    previous_dir = SharedPages.dir()
    dir = Path.join(System.tmp_dir!(), "neon-share-dir-#{Ecto.UUID.generate()}")
    Application.put_env(:food_street, :share_dir, dir)

    Application.put_env(:food_street, key,
      endpoint: "https://storage.example.com",
      bucket: "uploads",
      signing: [
        service: :s3,
        region: "us-east-2",
        access_key_id: "test",
        secret_access_key: "test"
      ],
      request: [plug: {Req.Test, ObjectStore}]
    )

    on_exit(fn ->
      Application.put_env(:food_street, :share_dir, previous_dir)
      File.rm_rf(dir)

      if previous,
        do: Application.put_env(:food_street, key, previous),
        else: Application.delete_env(:food_street, key)
    end)

    {:ok, admin} =
      Accounts.create_user(%{
        name: "Storage test",
        username: "storage_test",
        email: "storage@example.com",
        password: "password123",
        role: "admin"
      })

    {:ok, token, _} = Guardian.encode_and_sign(admin)
    %{admin: put_req_header(build_conn(), "authorization", "Bearer " <> token)}
  end

  test "uploads to the private bucket, serves the bytes, and keeps state across a folder rename",
       %{
         admin: admin
       } do
    html = "<html><head></head><body>From object storage</body></html>"
    file = Path.join(System.tmp_dir!(), "neon-share-#{Ecto.UUID.generate()}")
    File.write!(file, html)
    on_exit(fn -> File.rm(file) end)

    Req.Test.stub(ObjectStore, fn conn ->
      assert ["uploads", object_key] = conn.path_info
      assert {:ok, _} = Ecto.UUID.cast(object_key)
      assert ["AWS4-HMAC-SHA256 " <> _] = Plug.Conn.get_req_header(conn, "authorization")

      case conn.method do
        "PUT" ->
          assert {:ok, ^html, conn} = Plug.Conn.read_body(conn)
          Plug.Conn.send_resp(conn, 200, "")

        "GET" ->
          Plug.Conn.send_resp(conn, 200, html)

        "DELETE" ->
          Plug.Conn.send_resp(conn, 204, "")
      end
    end)

    assert %{"data" => %{"path" => "neon-verify"}} =
             admin
             |> post(~p"/api/admin/shared_pages/folders", %{"name" => "Neon verify"})
             |> json_response(201)

    upload = %Plug.Upload{path: file, filename: "index.html", content_type: "text/html"}

    assert %{"data" => [%{"path" => "neon-verify/index.html"}]} =
             admin
             |> post(~p"/api/admin/shared_pages", %{"dir" => "neon-verify", "file" => upload})
             |> json_response(201)

    refute File.exists?(Path.join(SharedPages.dir(), "neon-verify/index.html"))
    assert :ok = SharedPages.merge_state("neon-verify/index.html", %{"test" => "persisted"}, nil)

    assert %{"data" => %{"path" => "renamed"}} =
             admin
             |> put(~p"/api/admin/shared_pages/rename", %{
               "path" => "neon-verify",
               "name" => "Renamed"
             })
             |> json_response(200)

    page = get(build_conn(), ~p"/share/renamed/")
    assert html_response(page, 200) =~ "From object storage"
    assert html_response(page, 200) =~ ~s("test":"persisted")
    assert get_resp_header(page, "content-security-policy") |> hd() =~ "sandbox"
    assert build_conn() |> get(~p"/share/neon-verify/index.html") |> response(404)

    assert admin |> delete(~p"/api/admin/shared_pages?path=renamed") |> response(204)
    assert build_conn() |> get(~p"/share/renamed/index.html") |> response(404)
    assert SharedPages.get_state("renamed/index.html") == %{}
  end
end
