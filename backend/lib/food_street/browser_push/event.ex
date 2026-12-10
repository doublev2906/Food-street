defmodule FoodStreet.BrowserPush.Event do
  @moduledoc false

  # Keep amounts, account names and raw vendor replies off the lock screen.
  @fund "/app?tab=fund"
  @orders "/app"
  @admin_orders "/admin?tab=groups"

  def build(:group_opened, id),
    do: message(:all, "Có đợt đặt món mới", "Mở Food Street để đặt món.", group(id))

  def build(:group_closed, id),
    do: message(:all, "Đợt đặt món đã chốt", "Mở Food Street để xem đơn của bạn.", group(id))

  def build(:group_reopened, id),
    do:
      message(
        :all,
        "Đợt đặt món đã mở lại",
        "Mở Food Street để kiểm tra hoặc sửa đơn.",
        group(id)
      )

  def build(:group_cancelled, id),
    do: message(:all, "Đợt đặt món đã huỷ", "Mở Food Street để xem trạng thái đơn.", group(id))

  def build(:group_deleted, _),
    do: message(:all, "Đợt đặt món đã xoá", "Xem các đợt đang mở trên Food Street.", "/app")

  def build(:runners_picked, {id, runners}),
    do:
      message(
        ids(runners),
        "Bạn được chọn đi lấy đồ",
        "Mở Food Street để xem đợt đặt món.",
        group(id)
      )

  def build(:out_of_stock, {id, users}),
    do: message(ids(users), "Món bạn đặt đã hết", "Mở Food Street để kiểm tra đơn.", group(id))

  def build(:pickup_ready, {id, runners}),
    do:
      message(
        ids(runners),
        "Đồ ăn đã sẵn sàng để lấy",
        "Bạn được phân công đi lấy đồ đợt này.",
        group(id)
      )

  def build(:seller_payment, id),
    do:
      message(
        :admins,
        "Nhà bán nhắc thanh toán",
        "Mở Food Street để kiểm tra thanh toán.",
        admin_group(id)
      )

  def build(:seller_reply, id),
    do: message(:all, "Có phản hồi từ nhà bán", "Mở Food Street để xem đợt đặt món.", group(id))

  def build(:external_purchase, purchase),
    do:
      message(
        Enum.map(purchase.transactions, & &1.user_id),
        "Có khoản chia tiền mua ngoài",
        "Mở Quỹ của tôi để xem giao dịch của bạn.",
        @fund
      )

  def build(:balance_report, _),
    do: message(:all, "Báo số dư quỹ hằng ngày", "Mở Quỹ của tôi để xem số dư của bạn.", @fund)

  defp message(audience, title, body, destination) do
    {audience,
     %{title: title, body: body, destination: destination, notification_id: Ecto.UUID.generate()}}
  end

  defp group(nil), do: @orders
  defp group(id), do: @orders <> "?" <> URI.encode_query(%{group: id})
  defp admin_group(nil), do: @admin_orders
  defp admin_group(id), do: @admin_orders <> "&" <> URI.encode_query(%{group: id})
  defp ids(users), do: Enum.map(users, & &1.id)
end
