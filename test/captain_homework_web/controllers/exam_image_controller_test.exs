defmodule CaptainHomeworkWeb.ExamImageControllerTest do
  use CaptainHomeworkWeb.ConnCase, async: false
  import CaptainHomework.Fixtures
  import Phoenix.LiveViewTest
  alias CaptainHomework.{Repo, Uploads}

  test "the original illustration is rendered in both exercise and corrected copy", %{conn: conn} do
    l = lesson(profile())
    image_id = Ecto.UUID.generate()

    q =
      Map.put(question(), "images", [
        %{"id" => image_id, "storage_key" => "snapshot.png", "content_type" => "image/png"}
      ])

    e = exam(l, [q])
    {:ok, view, _} = live(conn, "/alice/controles/#{e.id}")
    selector = "#question-image-q1-#{image_id}[src='/alice/controles/#{e.id}/images/#{image_id}']"
    assert has_element?(view, selector)
    assert has_element?(view, ".question-illustrations #{selector}")

    Repo.update!(
      Ecto.Changeset.change(e,
        status: "completed",
        score: 20.0,
        submitted_at: DateTime.utc_now(),
        corrections: %{"q1" => %{"fraction" => 1.0, "points" => 4.0, "feedback" => "Bravo"}}
      )
    )

    {:ok, corrected, _} = live(conn, "/alice/controles/#{e.id}")
    assert has_element?(corrected, selector)
  end

  test "legend numbers are placed on the illustration above their corresponding fields", %{
    conn: conn
  } do
    nodes = [
      %{
        "shape" => "marker",
        "label" => "2",
        "x" => 350,
        "y" => 30,
        "width" => 50,
        "height" => 30
      },
      %{
        "shape" => "marker",
        "label" => "1",
        "x" => 100,
        "y" => 225,
        "width" => 50,
        "height" => 30
      }
    ]

    q =
      Map.merge(question("map", "diagram"), %{
        "diagram" => %{"nodes" => nodes},
        "slots" => ["1", "2"],
        "images" => [%{"id" => "globe", "storage_key" => "globe.png"}]
      })

    e = exam(lesson(profile()), [q])
    {:ok, view, _} = live(conn, "/alice/controles/#{e.id}")
    assert has_element?(view, ".legend-image > #question-image-map-globe")

    assert has_element?(
             view,
             ".legend-image > .legend-marker[style='left: 75.0%; top: 15.0%']",
             "2"
           )

    refute has_element?(view, "#question-map svg.diagram")

    for slot <- q["slots"] do
      assert has_element?(view, ".slot-inputs label[for='answer-map-#{slot}']", slot)
      assert has_element?(view, "#answer-map-#{slot}[name='answers[map][#{slot}]']")
    end
  end

  test "original illustrations require the owning child and exam", %{conn: conn} do
    l = lesson(profile())
    id = Ecto.UUID.generate()
    key = "question-#{id}.png"
    File.mkdir_p!(Uploads.directory())
    File.write!(Uploads.path(key), "original bytes")
    on_exit(fn -> File.rm(Uploads.path(key)) end)

    q =
      Map.put(question(), "images", [
        %{"id" => id, "storage_key" => key, "content_type" => "image/png"}
      ])

    e = exam(l, [q])
    assert get(conn, "/alice/controles/#{e.id}/images/#{id}").resp_body == "original bytes"
    assert_error_sent 404, fn -> get(conn, "/marius/controles/#{e.id}/images/#{id}") end
    other = exam(l)
    assert get(conn, "/alice/controles/#{other.id}/images/#{id}").status == 404
    Repo.delete!(e)
    assert_error_sent 404, fn -> get(conn, "/alice/controles/#{e.id}/images/#{id}") end
  end
end
