defmodule FoodStreet.BalanceReport do
  @moduledoc """
  Báo cập nhật số dư qua Chrome rồi gửi báo cáo vào Panchat lúc 17:00 (GMT+7).

  `run_tick/1` được `FoodStreet.OrderScheduler` gọi định kỳ. Tin gửi bằng **token bot**
  (`Panchat.bot_token/0`, env `PANCHAT_BOT_TOKEN`). Chống gửi trùng trong ngày bằng
  `job_runs` (key "balance_report"). Giờ tính theo giờ VN (UTC+7, không DST).
  """
  import Ecto.Query, warn: false
  require Logger

  alias FoodStreet.{BrowserPush, Repo, Panchat, Scheduling}
  alias FoodStreet.Accounts.User

  @job "balance_report"
  @report_hour 17
  @vn_offset_seconds 7 * 3600

  @doc """
  Một nhịp: nếu đã tới 17:00 (VN), ưu tiên Chrome rồi thử báo số dư vào Panchat.
  Trả `{:ok, :sent}` | `{:ok, :skipped, reason}` | `{:error, reason}`.
  """
  def run_tick(now_utc \\ DateTime.utc_now()) do
    {vn_date, vn_time} = vn_now(now_utc)

    cond do
      vn_time.hour < @report_hour ->
        {:ok, :skipped, :too_early}

      Scheduling.job_ran_on(@job) == vn_date ->
        {:ok, :skipped, :already_sent}

      true ->
        do_send(vn_date)
    end
  end

  defp do_send(vn_date) do
    BrowserPush.notify_once(["balance_report:#{vn_date}"], :balance_report)

    case Panchat.bot_token() do
      nil ->
        Logger.warning("[BalanceReport] chưa cấu hình PANCHAT_BOT_TOKEN — bỏ gửi Panchat")
        {:ok, :skipped, :no_bot_token}

      token ->
        case Panchat.send_balance_report(active_users(), vn_date, token) do
          {:ok, _} ->
            Scheduling.mark_job_ran(@job, vn_date)
            {:ok, :sent}

          {:error, reason} ->
            Logger.warning("[BalanceReport] gửi thất bại: #{inspect(reason)}")
            {:error, reason}
        end
    end
  end

  defp active_users do
    Repo.all(from u in User, where: u.active == true, order_by: [asc: u.name])
  end

  defp vn_now(now_utc) do
    vn = DateTime.add(now_utc, @vn_offset_seconds, :second)
    {DateTime.to_date(vn), DateTime.to_time(vn)}
  end
end
