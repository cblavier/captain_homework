defmodule CaptainHomeworkWeb.OCRRetryTest do
  use CaptainHomeworkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import CaptainHomework.Fixtures
  alias CaptainHomework.{Repo, Study, Uploads}

  test "failed OCR can be retried once without uploading the photo again", %{conn: conn} do
    keys = [:ai_provider, :uploads_dir, :extraction_analysis_callback]
    previous = Map.new(keys, &{&1, Application.fetch_env(:captain_homework, &1)})
    dir = Path.join(System.tmp_dir!(), "ocr-retry-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)
    Application.put_env(:captain_homework, :uploads_dir, dir)
    Application.put_env(:captain_homework, :ai_provider, CaptainHomework.ExtractionAI)
    parent = self()

    Application.put_env(:captain_homework, :extraction_analysis_callback, fn _, _ ->
      send(parent, {:ocr_started, self()})

      receive do
        :finish -> {:ok, %{"text" => "Texte reconnu"}}
      end
    end)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:captain_homework, key, value)
        {key, :error} -> Application.delete_env(:captain_homework, key)
      end)

      File.rm_rf(dir)
    end)

    lesson = lesson(profile())

    page =
      page(lesson) |> Ecto.Changeset.change(status: "error", error: "Échec OCR") |> Repo.update!()

    File.write!(Uploads.path(page.storage_key), "photo")
    {:ok, view, _} = live(conn, "/alice/lecons/#{lesson.id}?onglet=cours")
    assert has_element?(view, "#retry-ocr-#{page.id}", "Retenter OCR")
    refute has_element?(view, "#lesson-page-#{page.id} .error")

    view |> element("#retry-ocr-#{page.id}") |> render_click()
    assert_receive {:ocr_started, worker}
    ref = Process.monitor(worker)
    assert has_element?(view, "#page-progress-#{page.id}")
    refute has_element?(view, "#retry-ocr-#{page.id}")
    render_click(view, "retry_ocr", %{"id" => page.id})
    refute_receive {:ocr_started, _}

    send(worker, :finish)
    assert_receive {:DOWN, ^ref, :process, ^worker, :normal}
    updated = Study.get_page!(lesson.profile_id, page.id)
    assert updated.status == "ready"
    assert updated.text == "Texte reconnu"
    assert updated.error == nil
    assert updated.storage_key == page.storage_key
  end
end
