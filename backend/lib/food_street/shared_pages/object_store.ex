defmodule FoodStreet.SharedPages.ObjectStore do
  @moduledoc false
  require Logger

  def enabled?, do: Application.get_env(:food_street, :shared_page_object_storage) != nil

  def put(key, bytes) do
    case request(:put, key, body: bytes, headers: [{"content-type", "text/html"}]) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :write_failed}
    end
  end

  def get(key), do: request(:get, key, [])

  def delete(key) do
    case request(:delete, key, []) do
      {:ok, _} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  # Neon requires path-style addressing and AWS Signature Version 4.
  # https://neon.com/docs/storage/s3-compatibility
  defp request(method, key, options) do
    config = Application.fetch_env!(:food_street, :shared_page_object_storage)
    url = String.trim_trailing(config[:endpoint], "/") <> "/#{config[:bucket]}/#{key}"

    options =
      Keyword.merge(
        [
          method: method,
          url: url,
          aws_sigv4: config[:signing],
          decode_body: false,
          redirect: false,
          retry: false,
          receive_timeout: 8_000
        ],
        options ++ Keyword.get(config, :request, [])
      )

    case Req.request(options) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, %Req.Response{status: 404}} when method != :put -> {:error, :not_found}
      {:ok, %Req.Response{status: status}} -> unavailable(method, "HTTP #{status}")
      {:error, _} -> unavailable(method, "request failed")
    end
  end

  defp unavailable(method, reason) do
    Logger.warning("Shared-page object storage #{method}: #{reason}")
    {:error, :storage_unavailable}
  end
end
