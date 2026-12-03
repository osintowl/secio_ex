ExUnit.start()

defmodule SecioEx.TestHTTP do
  @moduledoc false

  @doc """
  JSON object from a Req plug conn.

  Current Plug leaves `body_params` unfetched when Req passes the raw
  request body. Older Plug exposed that body as a map. Tests accept both.
  """
  def body(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn) do
    raw =
      case conn.adapter do
        {_adapter, %{req_body: body}} when is_binary(body) -> body
        _other -> ""
      end

    case raw do
      "" -> %{}
      raw -> Jason.decode!(raw)
    end
  end

  def body(%Plug.Conn{body_params: params}), do: params
end
