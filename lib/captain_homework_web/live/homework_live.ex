defmodule CaptainHomeworkWeb.HomeworkLive do
  use CaptainHomeworkWeb, :live_view
  require Logger
  alias CaptainHomework.{Study, Exams, AI, Uploads, Repo, Resources, ReferenceExams}
  alias CaptainHomework.Study.{Page, Pages}
  alias CaptainHomeworkWeb.LearningPageComponents
  alias CaptainHomework.Exams.{Flashcards, QuestionRegeneration}
  import CaptainHomeworkWeb.QuestionTypePicker
  import CaptainHomeworkWeb.QuestionComponents
  import CaptainHomeworkWeb.FlashcardComponents
  import CaptainHomeworkWeb.GenerationComponents
  import Ecto.Query
  alias CaptainHomeworkWeb.ProfilePath
  import CaptainHomeworkWeb.ProfilePath, only: [child_path: 2]

  # LiveView requires a positive integer; the browser's largest safe integer removes
  # the application size ceiling without falling back to LiveView's default limit.
  @resource_upload_size 9_007_199_254_740_991

  # LiveView has no unlimited entry count; use the browser's largest safe integer.
  @upload_entries 9_007_199_254_740_991

  @impl true
  def mount(_params, session, socket) do
    profiles =
      if session["shared"],
        do: [],
        else: CaptainHomework.Accounts.profiles(socket.assigns.account)

    profile = Enum.find(profiles, &(&1.id == session["profile_id"])) || List.first(profiles)

    socket =
      assign(socket,
        shared: false,
        share_url: nil,
        share_mode: nil,
        share_expires_at: nil,
        form: to_form(%{}),
        lesson_form: lesson_form(),
        resource_form: to_form(%{"url" => ""}, as: :resource),
        rename_resource_id: nil,
        rename_resource_form: nil,
        available_question_types: [],
        subjects_form: nil,
        profiles: profiles,
        profile: profile,
        subjects: Study.subjects(),
        counts: %{},
        exam_counts: %{},
        home_panel: "subjects",
        home_exam_count: 0,
        home_exam_cursor: nil,
        home_exams_more?: false,
        home_exam_subscriptions: MapSet.new(),
        subject: nil,
        subject_tab: "lecons",
        lesson: nil,
        reference: nil,
        reference_exam_id: "",
        reference_options: [],
        reference_form:
          to_form(Study.ReferenceExam.changeset(%Study.ReferenceExam{date: Study.today()}, %{}),
            as: :reference
          ),
        subscribed_reference: nil,
        lesson_tab: "controles",
        exam: nil,
        contestation_question_id: nil,
        contestation_form: to_form(%{"explanation" => ""}, as: :contestation),
        contestation_running: false,
        regeneration_question_id: nil,
        replacement_question_ids: [],
        regeneration_form: to_form(%{"instructions" => ""}),
        replacement_types: [],
        generation_elapsed_ms: 0,
        generation_question_ids: [],
        exam_refresh_timer: nil,
        exam_sources: %{},
        source_page: nil,
        source_return_modal: nil,
        extraction_source: nil,
        extraction_count: 1,
        extraction_form: to_form(%{"instructions" => ""}, as: :extraction),
        extraction_ref: nil,
        extraction_error: nil,
        lessons_empty?: true,
        modal: nil,
        language_error: nil,
        page_title: "Accueil",
        error: nil,
        busy: false,
        busy_text: nil,
        upload_log_progress: %{},
        question_count: 10,
        exam_format: "classic",
        question_types: [],
        instructions: "",
        answers: %{},
        recording_questions: MapSet.new(),
        detail_page: nil,
        detail_page_id: nil,
        gallery_count: 0,
        illustration_count: 0,
        naming_page: nil,
        unresolved_count: 0,
        attachment_page: nil,
        attachment_options: [],
        attachment_form: to_form(%{}, as: :attachment),
        page_name_form: to_form(%{}, as: :page),
        ocr_text: nil,
        ocr_question: nil,
        saved: nil,
        subscribed_lesson: nil,
        subscribed_exam: nil,
        confirming: false
      )

    {:ok,
     socket
     |> stream(:home_exams, [])
     |> stream(:references, [])
     |> stream(:lessons, [])
     |> stream_configure(:resources, dom_id: &"resource-#{&1.id}")
     |> stream(:resources, [])
     |> stream_configure(:learning_pages, dom_id: &"lesson-page-#{&1.id}")
     |> stream(:learning_pages, [])
     |> stream_configure(:page_illustrations, dom_id: &"resource-image-#{&1.id}")
     |> stream(:page_illustrations, [])
     |> stream(:unresolved_illustrations, [])
     |> stream_configure(:generation_questions, dom_id: & &1.id)
     |> stream(:generation_questions, [])
     |> stream(:replacement_questions, [])
     |> allow_family_uploads(session["shared"])
     |> allow_upload(:answer_photo,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
       max_file_size: 12_000_000
     )}
  end

  defp allow_family_uploads(socket, true), do: socket

  defp allow_family_uploads(socket, _) do
    socket
    |> allow_upload(:pages,
      accept: ~w(.pdf .jpg .jpeg .png .webp),
      max_entries: @upload_entries,
      max_file_size: 12_000_000
    )
    |> allow_upload(:examples,
      auto_upload: true,
      progress: &log_upload_progress/3,
      accept: ~w(.jpg .jpeg .png .webp),
      max_entries: @upload_entries,
      max_file_size: 12_000_000
    )
    |> allow_upload(:resources,
      auto_upload: true,
      progress: &log_upload_progress/3,
      accept: ~w(.pdf .jpg .jpeg .png .webp .mp3 .mp4),
      max_entries: @upload_entries,
      max_file_size: @resource_upload_size
    )
  end

  @impl true
  def handle_params(params, url, socket) do
    profile =
      if params["child"] do
        Enum.find(socket.assigns.profiles, &ProfilePath.matches?(&1, params["child"])) ||
          raise Ecto.NoResultsError, queryable: CaptainHomework.Study.Profile
      else
        if socket.assigns.profile, do: Study.get_profile(socket.assigns.profile.id)
      end

    socket = assign(socket, profile: profile)
    socket = assign(socket, modal: nil, error: nil, busy: false, confirming: false)

    current_path = URI.parse(url).path

    cond do
      profile && params["child"] &&
          (String.starts_with?(current_path, "/enfants/") ||
             params["child"] != ProfilePath.slug(profile)) ->
        suffix = Regex.replace(~r{^/(?:enfants/)?[^/]+}, current_path, "")

        {:noreply,
         push_navigate(socket, to: child_path(profile, if(suffix == "", do: "/", else: suffix)))}

      profile && !params["child"] ->
        {:noreply, push_navigate(socket, to: child_path(profile, URI.parse(url).path))}

      profile == nil and socket.assigns.live_action != :settings ->
        {:noreply, assign(socket, page_title: "Mon espace")}

      true ->
        socket = load_page(socket, params)
        title = socket.assigns.page_title
        title = if profile, do: "#{profile.name} - #{title}", else: title
        {:noreply, assign(socket, page_title: title)}
    end
  end

  defp subject_preferences_form(nil), do: nil

  defp subject_preferences_form(profile) do
    to_form(%{"enabled_ids" => Enum.map(Study.enabled_subjects(profile), & &1.id)}, as: :subjects)
  end

  defp load_page(socket, params) do
    profile = socket.assigns.profile

    socket =
      if socket.assigns.live_action == :home, do: socket, else: subscribe_home_exams(socket, [])

    case socket.assigns.live_action do
      action when action in [:settings, :subjects_settings, :subject_preferences] ->
        assign(socket,
          page_title: if(action == :settings, do: "Paramètres", else: "Configuration"),
          subjects_form: subject_preferences_form(profile)
        )

      :home ->
        socket
        |> assign(
          page_title: "Accueil",
          home_panel: "subjects",
          counts: Study.counts(profile.id),
          exam_counts: Study.exam_status_counts(profile.id),
          subjects: Study.enabled_subjects(profile)
        )
        |> load_home_exams()

      :subject ->
        subject = Study.subject!(params["subject"])

        lessons = Study.lessons(profile.id, subject.id)

        socket
        |> assign(
          subject: subject,
          page_title: subject.name,
          lessons_empty?: lessons == [],
          subject_tab: if(params["onglet"] == "references", do: "references", else: "lecons")
        )
        |> assign(
          reference_form:
            to_form(Study.ReferenceExam.changeset(%Study.ReferenceExam{date: Study.today()}, %{}),
              as: :reference
            )
        )
        |> stream(:references, ReferenceExams.list(profile.id, subject.id), reset: true)
        |> stream(:lessons, lessons, reset: true)

      :reference ->
        reference = ReferenceExams.get!(profile.id, params["id"])

        socket
        |> subscribe(:reference, reference.id)
        |> assign(
          reference: reference,
          lesson: nil,
          subject: Study.subject!(reference.subject),
          page_title: reference.title,
          reference_form: to_form(Study.ReferenceExam.changeset(reference, %{}), as: :reference)
        )

      action when action in [:lesson, :new_exam] ->
        lesson = Study.get_lesson!(profile.id, params["id"])
        socket = subscribe(socket, :lesson, lesson.id)

        assign(socket,
          lesson: lesson,
          detail_page_id: params["page"],
          lesson_tab:
            if(params["onglet"] in ["cours", "ressources"],
              do: params["onglet"],
              else: "controles"
            ),
          subject: Study.subject!(lesson.subject),
          page_title:
            if(action == :new_exam,
              do: "Nouvelle évaluation",
              else:
                Map.get(
                  %{"cours" => "Leçons", "ressources" => "Ressources"},
                  params["onglet"],
                  "Évaluations"
                )
            ),
          reference_exam_id: "",
          reference_options:
            Enum.map(
              ReferenceExams.list(profile.id, lesson.subject),
              &{"#{&1.title} — #{date(&1.date)}", &1.id}
            ),
          instructions: "",
          exam_format: "classic",
          question_count: 10,
          available_question_types: CaptainHomework.QuestionDefinitions.available(lesson.subject),
          question_types:
            CaptainHomework.QuestionDefinitions.available(lesson.subject)
            |> Enum.filter(
              &(&1.work_duration == "quick" and
                  CaptainHomework.QuestionDefinitions.mode_allowed?(&1, "classic") and
                  CaptainHomework.QuestionDefinitions.generation_supported?(&1))
            )
            |> Enum.map(& &1.id)
        )
        |> assign_learning_pages()

      :exam ->
        exam = Study.get_exam!(profile.id, params["id"])
        Exams.recover_stale(exam)
        exam = Study.get_exam!(profile.id, params["id"])
        socket = subscribe(socket, :exam, exam.id)

        socket = schedule_exam_refresh(socket, exam)

        assign(socket,
          exam: exam,
          generation_elapsed_ms: generation_elapsed_ms(exam),
          exam_sources: CaptainHomework.Exams.Sources.for_exam(exam, profile.id),
          lesson: Repo.preload(exam.lesson, :pages),
          subject: Study.subject!(exam.lesson.subject),
          answers: exam.answers,
          error: exam.error,
          page_title: if(exam.format == "flashcard", do: "Flash cards", else: "Évaluation")
        )
        |> refresh_regeneration()
        |> stream_generation_history()
        |> configure_drawing_uploads()
        |> configure_recording_uploads()
    end
  end

  defp subscribe(socket, kind, id) do
    key =
      %{lesson: :subscribed_lesson, exam: :subscribed_exam, reference: :subscribed_reference}[
        kind
      ]

    old = socket.assigns[key]

    if connected?(socket) and old != id do
      if old, do: Phoenix.PubSub.unsubscribe(CaptainHomework.PubSub, "#{kind}:#{old}")
      Phoenix.PubSub.subscribe(CaptainHomework.PubSub, "#{kind}:#{id}")
    end

    assign(socket, key, id)
  end

  defp load_home_exams(socket, opts \\ []) do
    reset? = Keyword.get(opts, :reset, true)
    opts = Keyword.put_new(opts, :limit, 8)
    page = Study.recent_exams(socket.assigns.profile.id, Keyword.drop(opts, [:reset]))
    count = if reset?, do: 0, else: socket.assigns.home_exam_count
    ids = Enum.map(page.exams, & &1.id)
    ids = if reset?, do: ids, else: ids ++ MapSet.to_list(socket.assigns.home_exam_subscriptions)

    socket
    |> assign(
      home_exam_count: count + length(page.exams),
      home_exam_cursor: page.cursor,
      home_exams_more?: page.more?
    )
    |> subscribe_home_exams(ids)
    |> stream(:home_exams, page.exams, reset: reset?)
  end

  defp subscribe_home_exams(socket, ids) do
    old = socket.assigns.home_exam_subscriptions
    current = MapSet.new(ids)

    if connected?(socket) do
      for id <- MapSet.difference(old, current),
          do: Phoenix.PubSub.unsubscribe(CaptainHomework.PubSub, "exam:#{id}")

      for id <- MapSet.difference(current, old),
          do: Phoenix.PubSub.subscribe(CaptainHomework.PubSub, "exam:#{id}")
    end

    assign(socket, home_exam_subscriptions: current)
  end

  @impl true
  def handle_event("home_panel", %{"panel" => panel}, socket)
      when panel in ["subjects", "exams"] do
    {:noreply, assign(socket, home_panel: panel)}
  end

  def handle_event("more_home_exams", _, socket) do
    if socket.assigns.live_action == :home and socket.assigns.home_exams_more? do
      {:noreply, load_home_exams(socket, before: socket.assigns.home_exam_cursor, reset: false)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("explain_language", %{"question" => id, "index" => index}, socket) do
    exam = socket.assigns.exam

    errors =
      if exam && exam.status == "completed",
        do: get_in(exam.corrections, [id, "language_errors"]) || [],
        else: []

    case Integer.parse(index) do
      {index, ""} when index >= 0 ->
        case Enum.at(errors, index) do
          nil -> {:noreply, socket}
          error -> {:noreply, assign(socket, modal: "language_error", language_error: error)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("open_share", _, socket) do
    {:noreply, assign(socket, modal: "share_exam", share_url: nil, share_mode: nil, error: nil)}
  end

  def handle_event("open_regeneration", %{"id" => id}, socket) do
    exam = Study.get_exam!(socket.assigns.profile.id, socket.assigns.exam.id)

    if !socket.assigns.shared and QuestionRegeneration.allowed?(socket.assigns.account, exam, id) do
      question = Enum.find(exam.questions, &(&1["id"] == id))
      available = CaptainHomework.QuestionDefinitions.available(exam.lesson.subject)

      selected =
        Enum.filter(available, &(&1.id == question["definition_id"])) |> Enum.map(& &1.id)

      {:noreply,
       assign(socket,
         modal: "regenerate_question",
         regeneration_question_id: id,
         available_question_types: available,
         replacement_types: selected,
         regeneration_form: to_form(%{"instructions" => exam.regeneration["instructions"] || ""}),
         error: nil
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_regeneration", %{"job" => job_id}, socket) do
    if !socket.assigns.shared do
      QuestionRegeneration.cancel(
        socket.assigns.account,
        socket.assigns.profile.id,
        socket.assigns.exam.id,
        job_id
      )
    end

    {:noreply, refresh_exam(socket)}
  end

  def handle_event("validate_regeneration", params, socket) do
    if !socket.assigns.shared and socket.assigns.modal == "regenerate_question" and
         CaptainHomework.Accounts.parent?(socket.assigns.account) do
      persist_regeneration_instructions(socket, params)

      {:noreply,
       assign(socket,
         replacement_types: replacement_types(params, socket),
         regeneration_form: to_form(%{"instructions" => params["instructions"] || ""})
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("regenerate_question", params, socket) do
    if !socket.assigns.shared and socket.assigns.modal == "regenerate_question" and
         CaptainHomework.Accounts.parent?(socket.assigns.account) do
      id = socket.assigns.regeneration_question_id
      persist_regeneration_instructions(socket, params)

      case QuestionRegeneration.start(
             socket.assigns.account,
             socket.assigns.profile.id,
             socket.assigns.exam.id,
             id,
             replacement_types(params, socket),
             params["instructions"] || ""
           ) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(modal: nil, error: nil)
           |> refresh_exam()
           |> push_event("question-regeneration-started", %{id: id})}

        {:error, error} ->
          {:noreply, assign(socket, error: error)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_generation_history", _, socket) do
    if not socket.assigns.shared and socket.assigns.exam.generation_history != [] do
      {:noreply, socket |> assign(modal: "generation_history") |> stream_generation_history(true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("create_share", %{"mode" => mode}, socket) do
    case CaptainHomework.ExamShares.create(
           socket.assigns.profile.id,
           socket.assigns.exam.id,
           mode
         ) do
      {:ok, share, token} ->
        {:noreply,
         assign(socket,
           share_url: url(~p"/partage/#{token}"),
           share_mode: mode,
           share_expires_at: share.expires_at,
           error: nil
         )}

      {:error, _} ->
        {:noreply, assign(socket, error: "Ce partage n’est pas encore disponible.")}
    end
  end

  def handle_event("contest_correction", %{"id" => id}, socket) do
    exam = socket.assigns.exam

    if !socket.assigns.shared and is_map(exam) and exam.status == "completed" and
         is_map(exam.corrections[id]) and !socket.assigns.contestation_running do
      {:noreply,
       assign(socket,
         modal: "contest_correction",
         contestation_question_id: id,
         contestation_form: to_form(%{"explanation" => ""}, as: :contestation),
         error: nil
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("submit_contestation", %{"contestation" => params}, socket) do
    if !socket.assigns.shared and socket.assigns.modal == "contest_correction" and
         !socket.assigns.contestation_running do
      profile_id = socket.assigns.profile.id
      exam_id = socket.assigns.exam.id
      question_id = socket.assigns.contestation_question_id
      explanation = Map.get(params, "explanation", "")

      {:noreply,
       socket
       |> assign(
         contestation_running: true,
         error: nil,
         contestation_form: to_form(params, as: :contestation)
       )
       |> start_async({:contest_correction, exam_id}, fn ->
         CaptainHomework.Exams.Contestation.submit(profile_id, exam_id, question_id, explanation)
       end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_modal", %{"modal" => "resource_url"}, socket) do
    {:noreply,
     assign(socket,
       modal: "resource_url",
       error: nil,
       resource_form: to_form(%{"url" => ""}, as: :resource)
     )}
  end

  def handle_event("open_modal", %{"modal" => "lesson"}, socket) do
    {:noreply, assign(socket, modal: "lesson", error: nil, lesson_form: lesson_form())}
  end

  def handle_event("open_modal", %{"modal" => "reference"}, socket) do
    {:noreply,
     assign(socket,
       modal: "reference",
       error: nil,
       reference_form:
         to_form(Study.ReferenceExam.changeset(%Study.ReferenceExam{date: Study.today()}, %{}),
           as: :reference
         )
     )}
  end

  def handle_event("open_modal", %{"modal" => modal}, socket),
    do: {:noreply, assign(socket, modal: modal, error: nil)}

  def handle_event("close_modal", _, %{assigns: %{modal: "source"}} = socket) do
    {:noreply,
     assign(socket,
       modal: socket.assigns.source_return_modal,
       source_page: nil,
       source_return_modal: nil
     )}
  end

  def handle_event("preview_page", %{"id" => id}, socket) do
    document =
      if socket.assigns.live_action == :reference,
        do: socket.assigns.reference,
        else: socket.assigns.lesson

    if document && Enum.any?(document.pages, &(&1.id == id)) do
      page = Study.get_page!(socket.assigns.profile.id, id)

      {:noreply,
       assign(socket,
         modal: "source",
         source_page: page,
         source_return_modal: socket.assigns.modal
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_modal", _, socket),
    do: {:noreply, assign(socket, modal: nil, error: nil, ocr_text: nil, source_page: nil)}

  def handle_event("open_source", %{"id" => id}, socket) do
    allowed? =
      socket.assigns.exam_sources
      |> Map.values()
      |> List.flatten()
      |> Enum.any?(&(&1.page_id == id))

    if allowed? do
      page = Study.get_page!(socket.assigns.profile.id, id)
      {:noreply, assign(socket, modal: "source", source_page: page)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("validate", _, socket), do: {:noreply, socket}

  def handle_event("validate_lesson", %{"lesson" => %{"title" => title}}, socket) do
    {:noreply, assign(socket, lesson_form: lesson_form(title))}
  end

  def handle_event("cancel_upload", %{"name" => name, "ref" => ref}, socket) do
    upload =
      case name do
        "pages" -> :pages
        "examples" -> :examples
        "resources" -> :resources
        "answer_photo" -> :answer_photo
        "drawing-" <> _ -> name
      end

    {:noreply, cancel_upload(socket, upload, ref)}
  end

  def handle_event("create_lesson", %{"lesson" => %{"title" => title}}, socket) do
    socket = assign(socket, lesson_form: lesson_form(title))
    attrs = %{"title" => String.trim(title), "subject" => socket.assigns.subject.id}

    case Study.create_lesson(socket.assigns.profile, attrs) do
      {:ok, lesson} ->
        {socket, _} = save_uploads(socket, :pages, lesson, "lesson")

        {:noreply,
         push_navigate(socket,
           to: child_path(socket.assigns.profile, ~p"/lecons/#{lesson.id}?onglet=cours")
         )}

      _ ->
        {:noreply, assign(socket, error: "Donne un nom au chapitre (120 caractères maximum).")}
    end
  end

  def handle_event("upload_pages", _, socket) do
    {socket, _} = save_uploads(socket, :pages, socket.assigns.lesson, "lesson")
    {:noreply, socket |> assign(modal: nil) |> refresh_lesson()}
  end

  def handle_event("retry_ocr", %{"id" => id}, socket) do
    page = Study.get_page!(socket.assigns.profile.id, id)

    if page.kind in ["lesson", "resource"] and page.lesson_id == socket.assigns.lesson.id do
      {count, _} =
        Repo.update_all(from(p in Page, where: p.id == ^page.id and p.status == "error"),
          set: [status: "pending", error: nil]
        )

      if count == 1, do: launch_ocr(Repo.get!(Page, page.id))
    end

    {:noreply, refresh_lesson(socket)}
  end

  def handle_event("retry_example", %{"id" => id}, socket) do
    page = Study.get_page!(socket.assigns.profile.id, id)

    if page.kind == "example" and page.processing_stage == nil,
      do: CaptainHomework.ExampleStyles.schedule(page)

    {:noreply, refresh_lesson(socket)}
  end

  def handle_event("create_reference", %{"reference" => attrs}, socket) do
    case ReferenceExams.create(socket.assigns.profile, socket.assigns.subject.id, attrs) do
      {:ok, reference} ->
        {:noreply,
         push_navigate(socket,
           to: child_path(socket.assigns.profile, ~p"/references/#{reference.id}")
         )}

      {:error, changeset} ->
        {:noreply, assign(socket, reference_form: to_form(changeset, as: :reference))}
    end
  end

  def handle_event("update_reference", %{"reference" => attrs}, socket) do
    case ReferenceExams.update(socket.assigns.profile.id, socket.assigns.reference.id, attrs) do
      {:ok, reference} ->
        {:noreply,
         socket
         |> refresh_lesson()
         |> assign(
           reference_form: to_form(Study.ReferenceExam.changeset(reference, %{}), as: :reference)
         )
         |> put_flash(:info, "Contrôle de référence enregistré.")}

      {:error, changeset} ->
        {:noreply, assign(socket, reference_form: to_form(changeset, as: :reference))}
    end
  end

  def handle_event("delete_reference", _, socket) do
    {:ok, reference} =
      ReferenceExams.delete(socket.assigns.profile.id, socket.assigns.reference.id)

    {:noreply,
     push_navigate(socket,
       to:
         child_path(socket.assigns.profile, ~p"/matieres/#{reference.subject}") <>
           "?onglet=references"
     )}
  end

  def handle_event("upload_examples", _, %{assigns: %{live_action: :reference}} = socket) do
    {socket, _} = save_uploads(socket, :examples, socket.assigns.reference, "example")
    {:noreply, refresh_lesson(socket)}
  end

  def handle_event("upload_resources", _, socket) do
    results =
      consume_uploads_in_selection_order(socket, :resources, fn %{path: path}, entry ->
        {:ok,
         Resources.create_upload(
           socket.assigns.profile.id,
           socket.assigns.lesson.id,
           path,
           entry.client_name
         )}
      end)

    resources = for {:ok, resource} <- results, do: resource

    if resources != [] do
      Task.Supervisor.start_child(CaptainHomework.Tasks, fn ->
        Enum.each(resources, &Resources.process(&1.id))
      end)
    end

    socket =
      Enum.reduce(results, socket, fn
        {:ok, _resource}, socket ->
          socket

        {:error, reason}, socket ->
          put_flash(socket, :error, AI.message(reason))
      end)

    {:noreply, refresh_lesson(socket)}
  end

  def handle_event("validate_resource_url", %{"resource" => params}, socket) do
    {:noreply, assign(socket, resource_form: to_form(params, as: :resource), error: nil)}
  end

  def handle_event("add_resource_url", %{"resource" => %{"url" => url}}, socket) do
    socket = assign(socket, resource_form: to_form(%{"url" => url}, as: :resource))

    case Resources.create_url(
           socket.assigns.profile.id,
           socket.assigns.lesson.id,
           String.trim(url)
         ) do
      {:ok, resource} ->
        launch_resource(resource)

        {:noreply,
         socket
         |> assign(resource_form: to_form(%{"url" => ""}, as: :resource), modal: nil, error: nil)
         |> refresh_lesson()}

      {:error, reason} ->
        {:noreply, assign(socket, error: AI.message(reason))}
    end
  end

  def handle_event("retry_resource", %{"id" => id}, socket) do
    case Resources.retry(socket.assigns.profile.id, id) do
      {:ok, resource} ->
        launch_resource(resource)
        {:noreply, refresh_lesson(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, AI.message(reason))}
    end
  end

  def handle_event("rename_resource", %{"id" => id}, socket) do
    resource = Enum.find(socket.assigns.lesson.resources, &(&1.id == id))

    if resource do
      form = Resources.change_title(resource, %{title: resource_title(resource)})

      {:noreply,
       assign(socket,
         modal: "rename_resource",
         rename_resource_id: resource.id,
         rename_resource_form: to_form(form, as: :resource)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save_resource_name", %{"resource" => attrs}, socket) do
    case Resources.rename(
           socket.assigns.profile.id,
           socket.assigns.lesson.id,
           socket.assigns.rename_resource_id,
           attrs
         ) do
      {:ok, _resource} ->
        {:noreply, socket |> assign(modal: nil) |> refresh_lesson()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, rename_resource_form: to_form(changeset, as: :resource))}

      {:error, :not_found} ->
        {:noreply, socket |> assign(modal: nil) |> put_flash(:error, "Ressource introuvable.")}
    end
  end

  def handle_event("delete_resource", %{"id" => id}, socket) do
    case Resources.delete(socket.assigns.profile.id, id) do
      {:ok, _} -> {:noreply, refresh_lesson(socket)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, AI.message(reason))}
    end
  end

  def handle_event("open_resource_image", params, socket),
    do: handle_event("preview_page", params, socket)

  def handle_event("extract_page", %{"id" => id}, socket) do
    cond do
      socket.assigns.extraction_ref && socket.assigns.extraction_source.id == id ->
        {:noreply, assign(socket, modal: "extract_illustrations")}

      socket.assigns.extraction_ref ->
        {:noreply, put_flash(socket, :info, "Une extraction est déjà en cours.")}

      true ->
        case Resources.Extraction.source(socket.assigns.profile.id, socket.assigns.lesson.id, id) do
          {:ok, page} ->
            {:noreply,
             assign(socket,
               modal: "extract_illustrations",
               extraction_source: page,
               extraction_count: 1,
               extraction_error: nil,
               extraction_form: to_form(%{"instructions" => ""}, as: :extraction)
             )}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, AI.message(reason))}
        end
    end
  end

  def handle_event(event, _, %{assigns: %{extraction_ref: ref}} = socket)
      when not is_nil(ref) and
             event in ["change_extraction_count", "configure_extraction", "extract_illustrations"],
      do: {:noreply, socket}

  def handle_event("change_extraction_count", %{"delta" => delta}, socket)
      when delta in ["-1", "1"] do
    count =
      (socket.assigns.extraction_count + String.to_integer(delta))
      |> max(1)

    {:noreply, assign(socket, extraction_count: count)}
  end

  def handle_event("configure_extraction", %{"extraction" => params}, socket) do
    {:noreply,
     assign(socket,
       extraction_form: to_form(Map.take(params, ["instructions"]), as: :extraction),
       extraction_error: nil
     )}
  end

  def handle_event("extract_illustrations", %{"extraction" => params}, socket) do
    profile_id = socket.assigns.profile.id
    source = socket.assigns.extraction_source
    count = socket.assigns.extraction_count
    instructions = params["instructions"] || ""
    owner = self()
    ref = make_ref()

    socket =
      assign(socket, extraction_form: to_form(%{"instructions" => instructions}, as: :extraction))

    if source && socket.assigns.modal == "extract_illustrations" do
      case Task.Supervisor.start_child(CaptainHomework.Tasks, fn ->
             result =
               Resources.Extraction.extract(
                 profile_id,
                 source.lesson_id,
                 source.id,
                 count,
                 instructions
               )

             send(owner, {:illustrations_extracted, ref, result})
           end) do
        {:ok, _} ->
          {:noreply, assign(socket, extraction_ref: ref, extraction_error: nil)}

        {:error, _} ->
          {:noreply,
           assign(socket, extraction_error: "L’extraction n’a pas pu démarrer. Réessaie.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("delete_resource_image", %{"id" => id}, socket) do
    case Resources.delete_image(socket.assigns.profile.id, socket.assigns.lesson.id, id) do
      {:ok, _} ->
        {:noreply, refresh_lesson(socket)}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Cette image n’est plus disponible.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, AI.message(reason))}
    end
  end

  def handle_event("attach_illustration", %{"id" => id}, socket) do
    page =
      Enum.find(
        socket.assigns.lesson.pages,
        &(&1.id == id and &1.association_status == "unresolved")
      )

    options =
      socket.assigns.lesson.pages
      |> Enum.filter(&(&1.kind in ["lesson", "resource"] and not &1.legacy_hidden))
      |> Enum.map(&{Pages.name(&1), &1.id})

    if page do
      {:noreply,
       assign(socket,
         modal: "attach_illustration",
         attachment_page: page,
         attachment_options: options,
         attachment_form: to_form(%{"parent_page_id" => ""}, as: :attachment)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "save_illustration_parent",
        %{"attachment" => %{"parent_page_id" => parent_id}},
        socket
      ) do
    if Enum.any?(socket.assigns.attachment_options, fn {_, id} -> id == parent_id end) do
      case Pages.attach(
             socket.assigns.profile.id,
             socket.assigns.lesson.id,
             socket.assigns.attachment_page.id,
             parent_id
           ) do
        {:ok, _} -> {:noreply, socket |> assign(modal: nil) |> refresh_lesson()}
        _ -> {:noreply, put_flash(socket, :error, "Ce rattachement n’est plus possible.")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("rename_page", %{"id" => id}, socket) do
    page = Study.get_page!(socket.assigns.profile.id, id)

    if page.lesson_id == socket.assigns.lesson.id do
      {:noreply,
       assign(socket,
         modal: "rename_page",
         naming_page: page,
         page_name_form: to_form(Pages.change_name(page, %{}), as: :page)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save_page_name", %{"page" => attrs}, socket) do
    case Pages.rename(
           socket.assigns.profile.id,
           socket.assigns.lesson.id,
           socket.assigns.naming_page.id,
           attrs
         ) do
      {:ok, _} ->
        {:noreply, socket |> assign(modal: nil) |> refresh_lesson()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, page_name_form: to_form(changeset, as: :page))}

      _ ->
        {:noreply, socket}
    end
  end

  # Ignore retired OCR actions from browser tabs opened before the read-only view.
  def handle_event(event, _, socket)
      when event in ~w(save_page_detail validate_page_detail edit_page validate_page save_page transcribe_page),
      do: {:noreply, socket}

  def handle_event("delete_lesson", _, socket) do
    case Study.delete_lesson(socket.assigns.profile.id, socket.assigns.lesson.id) do
      {:ok, lesson} ->
        {:noreply,
         push_navigate(socket,
           to: child_path(socket.assigns.profile, ~p"/matieres/#{lesson.subject}")
         )}

      {:error, :not_empty} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Impossible de supprimer un chapitre contenant des leçons, des évaluations ou des ressources."
         )}
    end
  end

  def handle_event("redo_exam", _, socket) do
    case Exams.redo(socket.assigns.profile.id, socket.assigns.exam.id) do
      {:ok, exam} ->
        {:noreply,
         push_navigate(socket, to: child_path(socket.assigns.profile, ~p"/controles/#{exam.id}"))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Impossible de refaire cette évaluation pour le moment.")}
    end
  end

  def handle_event("delete_exam", _, socket) do
    case Study.delete_exam(
           socket.assigns.profile.id,
           socket.assigns.exam.id,
           socket.assigns.account
         ) do
      {:ok, exam} ->
        {:noreply,
         push_navigate(socket,
           to: child_path(socket.assigns.profile, ~p"/lecons/#{exam.lesson_id}")
         )}

      {:error, :already_submitted} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Cette évaluation ne peut pas être supprimée dans son état actuel."
         )}
    end
  end

  def handle_event("reorder_page", %{"id" => id, "before_id" => before_id}, socket) do
    case Study.reorder_page(socket.assigns.profile.id, socket.assigns.lesson.id, id, before_id) do
      {:ok, _} ->
        {:noreply, refresh_lesson(socket)}

      {:error, :unchanged} ->
        {:noreply, socket}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Cette page ne peut pas être déplacée pour le moment.")}
    end
  end

  def handle_event("move_page", %{"id" => id, "direction" => direction}, socket)
      when direction in ["previous", "next"] do
    result =
      if socket.assigns.live_action == :reference do
        ReferenceExams.move_page(
          socket.assigns.profile.id,
          socket.assigns.reference.id,
          id,
          direction
        )
      else
        Study.move_page(socket.assigns.profile.id, socket.assigns.lesson.id, id, direction)
      end

    case result do
      {:ok, _} ->
        {:noreply, refresh_lesson(socket)}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Cette page n’est plus disponible.")}

      {:error, :unavailable} ->
        {:noreply, put_flash(socket, :error, "Attends la fin de l’analyse de cette ressource.")}
    end
  end

  def handle_event("delete_page", %{"id" => id}, socket) do
    page = Study.get_page!(socket.assigns.profile.id, id)

    case Study.delete_page(page) do
      {:ok, _} -> {:noreply, socket |> assign(detail_page_id: nil) |> refresh_lesson()}
      {:error, reason} -> {:noreply, put_flash(socket, :error, AI.message(reason))}
    end
  end

  def handle_event("save_subjects", %{"subjects" => params}, socket) do
    enabled_ids = params["enabled_ids"] || []

    enabled_ids =
      if is_list(enabled_ids), do: Enum.reject(enabled_ids, &(&1 == "")), else: enabled_ids

    case socket.assigns.profile && Study.save_subjects(socket.assigns.profile, enabled_ids) do
      {:ok, profile} ->
        {:noreply,
         socket
         |> assign(profile: profile, subjects_form: subject_preferences_form(profile))
         |> put_flash(:info, "Matières enregistrées pour #{profile.name}.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Impossible d’enregistrer les matières.")}
    end
  end

  def handle_event("configure_exam", params, socket) do
    {:noreply,
     assign(socket,
       instructions: params["instructions"] || socket.assigns.instructions,
       reference_exam_id: params["reference_exam_id"] || socket.assigns.reference_exam_id,
       exam_format: selected_exam_format(params, socket),
       question_types: selected_question_types(params, socket)
     )}
  end

  def handle_event("change_count", %{"delta" => delta}, socket) do
    value = socket.assigns.question_count + String.to_integer(delta)
    {:noreply, assign(socket, question_count: value |> max(1) |> min(30))}
  end

  def handle_event(event, _, %{assigns: %{busy: true}} = socket)
      when event in ["generate_exam", "resume_generation"], do: {:noreply, socket}

  def handle_event("generate_exam", params, socket) do
    case Exams.generate(
           socket.assigns.profile.id,
           socket.assigns.lesson.id,
           socket.assigns.question_count,
           params["instructions"] || socket.assigns.instructions,
           question_types: selected_question_types(params, socket),
           reference_exam_id: params["reference_exam_id"] || socket.assigns.reference_exam_id,
           format: selected_exam_format(params, socket),
           background: true
         ) do
      {:ok, exam} ->
        {:noreply,
         socket
         |> assign(error: nil, busy: true)
         |> push_navigate(to: child_path(socket.assigns.profile, ~p"/controles/#{exam.id}"))}

      {:error, reason} ->
        {:noreply, assign(socket, error: AI.message(reason))}
    end
  end

  def handle_event("resume_generation", _, socket) do
    case Exams.resume_generation(socket.assigns.profile.id, socket.assigns.exam.id,
           background: true
         ) do
      {:ok, _} -> {:noreply, socket |> assign(error: nil) |> refresh_exam()}
      {:error, reason} -> {:noreply, assign(socket, error: AI.message(reason))}
    end
  end

  def handle_event("order_answer", %{"id" => id, "action" => action}, socket) do
    case Study.order_answer(socket.assigns.profile.id, socket.assigns.exam.id, id, action) do
      {:ok, exam} ->
        {:noreply,
         assign(socket,
           exam: exam,
           answers: exam.answers,
           saved: System.system_time(:millisecond)
         )}

      {:error, _} ->
        {:noreply, refresh_exam(socket)}
    end
  end

  def handle_event("save_answers", %{"answers" => answers}, socket) do
    case Study.save_answers(socket.assigns.profile.id, socket.assigns.exam.id, answers) do
      {:ok, exam} ->
        {:noreply,
         assign(socket,
           exam: exam,
           answers: exam.answers,
           saved: System.system_time(:millisecond)
         )}

      _ ->
        {:noreply, refresh_exam(socket)}
    end
  end

  def handle_event("save_answers", _, socket), do: {:noreply, socket}

  def handle_event("recording_state", %{"id" => id, "active" => active}, socket) do
    ids = socket.assigns.recording_questions
    ids = if active == true, do: MapSet.put(ids, id), else: MapSet.delete(ids, id)
    {:noreply, assign(socket, recording_questions: ids)}
  end

  def handle_event("cancel_recording_upload", %{"id" => id}, socket) do
    name = recording_upload_name(socket.assigns.exam, id)
    upload = socket.assigns.uploads[name]

    socket =
      if upload,
        do: Enum.reduce(upload.entries, socket, &cancel_upload(&2, name, &1.ref)),
        else: socket

    {:noreply,
     socket
     |> assign(recording_questions: MapSet.delete(socket.assigns.recording_questions, id))
     |> push_event("recording:saved", %{
       id: id,
       error: "Envoi annulé. Tu peux réenregistrer ta réponse."
     })}
  end

  def handle_event("remove_recording", %{"id" => id}, socket) do
    case CaptainHomework.Exams.RecordingAnswers.remove(
           socket.assigns.profile.id,
           socket.assigns.exam.id,
           id
         ) do
      {:ok, exam} -> {:noreply, assign(socket, exam: exam, answers: exam.answers, error: nil)}
      {:error, error} -> {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event("validate_card", params, socket) do
    if recording_pending?(socket.assigns.recording_questions, socket.assigns.uploads) do
      {:noreply,
       assign(socket, error: "Termine l’enregistrement et attends la fin de son envoi.")}
    else
      validate_card(params, socket)
    end
  end

  def handle_event("browse_card", %{"direction" => direction}, socket) do
    if !socket.assigns.shared and CaptainHomework.Accounts.parent?(socket.assigns.account) do
      Flashcards.browse(socket.assigns.profile.id, socket.assigns.exam.id, direction)
      {:noreply, refresh_exam(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("next_card", %{"id" => id}, socket) do
    case Flashcards.advance(socket.assigns.profile.id, socket.assigns.exam.id, id) do
      {:ok, exam} ->
        socket = refresh_exam(socket)

        if exam.status == "completed",
          do: {:noreply, socket},
          else: {:noreply, push_event(socket, "flashcard:advanced", %{})}

      {:error, _} ->
        {:noreply, push_event(refresh_exam(socket), "flashcard:advance-cancelled", %{})}
    end
  end

  def handle_event("confirm_submit", params, socket) do
    if drawing_upload_pending?(socket.assigns.uploads) or
         recording_pending?(socket.assigns.recording_questions, socket.assigns.uploads) do
      {:noreply,
       assign(socket,
         error: "Termine l’enregistrement et attends la fin des envois avant de rendre ta copie."
       )}
    else
      answers = params["answers"] || socket.assigns.answers

      case Study.save_answers(socket.assigns.profile.id, socket.assigns.exam.id, answers) do
        {:ok, exam} ->
          {:noreply, assign(socket, exam: exam, answers: exam.answers, confirming: true)}

        {:error, _} ->
          {:noreply, socket |> assign(confirming: false) |> refresh_exam()}
      end
    end
  end

  def handle_event("cancel_submit", _, socket), do: {:noreply, assign(socket, confirming: false)}

  def handle_event("submit_exam", params, socket) do
    if recording_pending?(socket.assigns.recording_questions, socket.assigns.uploads) do
      {:noreply, assign(socket, confirming: false, error: "Attends la fin de l’enregistrement.")}
    else
      submit_exam(params, socket)
    end
  end

  def handle_event("remove_drawing_photo", %{"id" => id}, socket) do
    case CaptainHomework.Exams.PhotoAnswers.remove(
           socket.assigns.profile.id,
           socket.assigns.exam.id,
           id
         ) do
      {:ok, exam} -> {:noreply, assign(socket, exam: exam, answers: exam.answers, error: nil)}
      {:error, message} -> {:noreply, assign(socket, error: message)}
    end
  end

  def handle_event("open_ocr", %{"id" => id}, socket) do
    q = Enum.find(socket.assigns.exam.questions, &(&1["id"] == id))

    if q && q["type"] in ~w(long reading definition listening) &&
         socket.assigns.exam.status == "in_progress" do
      {:noreply,
       assign(socket, modal: "answer_photo", ocr_question: id, ocr_text: nil, error: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("transcribe_answer", _, socket) do
    results =
      consume_uploaded_entries(socket, :answer_photo, fn %{path: path}, _ ->
        data = File.read!(path)

        {:ok,
         case Uploads.image_type(data) do
           {:ok, type, _} -> {data, type}
           _ -> :invalid
         end}
      end)

    case results do
      [{data, type}] ->
        {:noreply,
         socket
         |> assign(busy: true, busy_text: "Lecture de ta réponse…")
         |> start_async(:ocr_answer, fn -> AI.transcribe(data, type) end)}

      _ ->
        {:noreply, assign(socket, error: "Choisis une photo JPEG, PNG ou WebP.")}
    end
  end

  def handle_event("use_transcription", %{"text" => text}, socket) do
    answers = Map.put(socket.assigns.answers, socket.assigns.ocr_question, text)

    case Study.save_answers(socket.assigns.profile.id, socket.assigns.exam.id, answers) do
      {:ok, exam} ->
        {:noreply, assign(socket, answers: exam.answers, exam: exam, modal: nil, ocr_text: nil)}

      _ ->
        {:noreply, refresh_exam(socket)}
    end
  end

  @impl true
  def handle_async({:contest_correction, exam_id}, {:ok, {:ok, _exam}}, socket) do
    socket = assign(socket, contestation_running: false)

    socket =
      if socket.assigns.exam && socket.assigns.exam.id == exam_id do
        socket
        |> refresh_exam()
        |> assign(modal: nil)
        |> put_flash(:info, "La correction a été réexaminée et la note recalculée.")
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_async({:contest_correction, _}, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> AI.message(reason)
        _ -> "La vérification a échoué. Réessaie."
      end

    {:noreply, assign(socket, contestation_running: false, error: reason)}
  end

  def handle_async(:ocr_answer, {:ok, {:ok, text}}, socket),
    do: {:noreply, assign(socket, busy: false, ocr_text: text)}

  def handle_async(_, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, busy: false, error: AI.message(reason))}

  def handle_async(_, {:exit, _}, socket),
    do: {:noreply, assign(socket, busy: false, error: "L’opération a été interrompue. Réessaie.")}

  @impl true
  def handle_info(
        {:illustrations_extracted, ref, result},
        %{assigns: %{extraction_ref: ref}} = socket
      ) do
    socket = assign(socket, extraction_ref: nil)

    case result do
      {:ok, pages} ->
        socket =
          if socket.assigns.lesson &&
               socket.assigns.lesson.id == socket.assigns.extraction_source.lesson_id,
             do: refresh_lesson(socket),
             else: socket

        socket =
          if socket.assigns.modal == "extract_illustrations",
            do: assign(socket, modal: nil),
            else: socket

        {:noreply,
         put_flash(
           socket,
           :info,
           "#{count_label(length(pages), "illustration extraite", "illustrations extraites")}. L’originale est conservée."
         )}

      {:error, reason} ->
        socket =
          if socket.assigns.modal == "extract_illustrations",
            do: assign(socket, extraction_error: AI.message(reason)),
            else: put_flash(socket, :error, AI.message(reason))

        {:noreply, socket}
    end
  end

  def handle_info({:illustrations_extracted, _, _}, socket), do: {:noreply, socket}

  def handle_info(:lesson_updated, socket), do: {:noreply, refresh_lesson(socket)}

  def handle_info(message, socket) when message in [:exam_updated, :refresh_exam] do
    case socket.assigns.live_action do
      :exam ->
        socket = refresh_exam(socket)

        {:noreply, schedule_exam_refresh(socket, socket.assigns.exam)}

      :home ->
        {:noreply,
         socket
         |> assign(:exam_counts, Study.exam_status_counts(socket.assigns.profile.id))
         |> load_home_exams(limit: max(socket.assigns.home_exam_count, 8))}

      _ ->
        {:noreply, socket}
    end
  end

  defp lesson_form(title \\ "") do
    %Study.Lesson{}
    |> Ecto.Changeset.change(title: title)
    |> to_form(as: :lesson)
  end

  defp refresh_lesson(%{assigns: %{live_action: :reference}} = socket) do
    reference = ReferenceExams.get!(socket.assigns.profile.id, socket.assigns.reference.id)
    assign(socket, reference: reference, page_title: reference.title)
  end

  defp refresh_lesson(%{assigns: %{lesson: nil}} = socket), do: socket

  defp refresh_lesson(socket) do
    lesson = Study.get_lesson!(socket.assigns.profile.id, socket.assigns.lesson.id)
    socket |> assign(lesson: lesson) |> assign_learning_pages()
  end

  # The shared LiveView only delegates exam interactions after checking its capability.
  def load_shared_exam(socket, exam, profile) do
    socket
    |> assign(
      shared: true,
      profile: profile,
      exam: exam,
      lesson: %{exam.lesson | pages: []},
      subject: Study.subject!(exam.lesson.subject),
      answers: exam.answers,
      exam_sources: %{},
      error: exam.error,
      page_title: "Évaluation partagée"
    )
    |> subscribe(:exam, exam.id)
    |> schedule_exam_refresh(exam)
    |> configure_drawing_uploads()
    |> configure_recording_uploads()
  end

  defp refresh_exam(socket) do
    exam = Study.get_exam!(socket.assigns.profile.id, socket.assigns.exam.id)
    Exams.recover_stale(exam)
    exam = Study.get_exam!(socket.assigns.profile.id, exam.id)

    assign(socket,
      exam: exam,
      generation_elapsed_ms: generation_elapsed_ms(exam),
      exam_sources:
        if(socket.assigns.shared,
          do: %{},
          else: CaptainHomework.Exams.Sources.for_exam(exam, socket.assigns.profile.id)
        ),
      answers: exam.answers,
      error: exam.error
    )
    |> refresh_regeneration()
    |> stream_generation_history()
    |> configure_drawing_uploads()
    |> configure_recording_uploads()
  end

  defp replacement_types(params, socket) do
    allowed =
      socket.assigns.available_question_types
      |> Enum.filter(
        &(CaptainHomework.QuestionDefinitions.mode_allowed?(&1, socket.assigns.exam.format) and
            CaptainHomework.QuestionDefinitions.generation_supported?(&1))
      )
      |> Enum.map(& &1.id)

    params
    |> Map.get("question_types", [])
    |> List.wrap()
    |> Enum.filter(&(&1 in allowed))
    |> Enum.uniq()
  end

  defp persist_regeneration_instructions(socket, params) do
    QuestionRegeneration.save_instructions(
      socket.assigns.account,
      socket.assigns.profile.id,
      socket.assigns.exam.id,
      params["instructions"] || ""
    )
  end

  defp regeneration_target?(exam, question),
    do: QuestionRegeneration.pending?(exam, question["id"])

  defp refresh_regeneration(socket) do
    jobs = if socket.assigns.shared, do: [], else: QuestionRegeneration.jobs(socket.assigns.exam)

    Enum.each(jobs, fn job ->
      Exams.recover_stale(job)
      job = Repo.get!(CaptainHomework.Study.Exam, job.id)

      if job.status != "generating" and
           QuestionRegeneration.state(socket.assigns.exam, job.regeneration["question_id"])[
             "status"
           ] == "generating",
         do: QuestionRegeneration.finished(job)
    end)

    exam =
      if jobs != [],
        do: Study.get_exam!(socket.assigns.profile.id, socket.assigns.exam.id),
        else: socket.assigns.exam

    entries =
      Enum.flat_map(QuestionRegeneration.jobs(exam), fn job ->
        question_id =
          job.regeneration["question_id"] ||
            Enum.find_value(QuestionRegeneration.states(exam), fn {id, s} ->
              if s["job_id"] == job.id, do: id
            end)

        position = Enum.find_index(exam.questions, &(&1["id"] == question_id)) || 0

        job
        |> Exams.GenerationHistory.initialize()
        |> Exams.GenerationHistory.entries()
        |> Enum.map(fn entry ->
          title =
            if entry["title"] == "Question #{entry["position"]}",
              do: "Question #{position + 1}",
              else: entry["title"]

          entry
          |> Map.put("position", position + 1)
          |> Map.put("title", title)
          |> Map.put("question_id", question_id)
          |> Map.put(:id, "replacement-#{job.id}-#{entry.id}")
        end)
      end)

    ids = Enum.map(entries, & &1.id)

    socket =
      Enum.reduce(socket.assigns.replacement_question_ids -- ids, socket, fn id, socket ->
        stream_delete_by_dom_id(socket, :replacement_questions, "replacement_questions-#{id}")
      end)

    socket
    |> assign(exam: exam, answers: exam.answers, replacement_question_ids: ids)
    |> stream(:replacement_questions, entries)
    |> schedule_exam_refresh(exam)
  end

  defp stream_generation_history(socket, reset \\ false) do
    entries =
      if socket.assigns.shared, do: [], else: Exams.GenerationHistory.entries(socket.assigns.exam)

    ids = Enum.map(entries, & &1.id)
    old_ids = socket.assigns.generation_question_ids

    socket =
      Enum.reduce(old_ids -- ids, socket, &stream_delete_by_dom_id(&2, :generation_questions, &1))

    socket
    |> assign(generation_question_ids: ids)
    |> stream(:generation_questions, entries, reset: reset)
  end

  defp submit_exam(_, socket) do
    case Exams.submit(socket.assigns.profile.id, socket.assigns.exam.id, socket.assigns.answers) do
      {:ok, _} ->
        Process.send_after(self(), :refresh_exam, 2000)

        {:noreply,
         socket
         |> assign(confirming: false, error: nil)
         |> refresh_exam()
         |> push_event("exam-submitted", %{})}

      _ ->
        {:noreply, refresh_exam(socket)}
    end
  end

  defp validate_card(params, socket) do
    id = params["question_id"]
    answer = get_in(params, ["answers", id]) || ""

    case Flashcards.submit(socket.assigns.profile.id, socket.assigns.exam.id, id, answer) do
      {:ok, _} ->
        Process.send_after(self(), :refresh_exam, 2000)
        {:noreply, refresh_exam(socket)}

      {:error, _} ->
        {:noreply, refresh_exam(socket)}
    end
  end

  def recording_upload_name(exam, question_id), do: "recording-#{exam.id}-#{question_id}"

  def recording_src(profile, exam, id) do
    case exam.answers[id] do
      %{"id" => asset_id} ->
        CaptainHomeworkWeb.ProfilePath.child_path(
          profile,
          "/controles/#{exam.id}/audio/#{asset_id}"
        )

      _ ->
        nil
    end
  end

  def recording_pending?(questions, uploads) do
    MapSet.size(questions) > 0 or
      Enum.any?(uploads, fn
        {"recording-" <> _, upload} -> upload.entries != []
        _ -> false
      end)
  end

  defp configure_recording_uploads(socket) do
    exam = socket.assigns.exam

    if exam.status == "in_progress" do
      Enum.reduce(exam.questions, socket, fn question, acc ->
        name = recording_upload_name(exam, question["id"])

        if question["type"] == "pronunciation" and not Map.has_key?(acc.assigns.uploads, name) do
          allow_upload(acc, name,
            auto_upload: true,
            accept: ~w(audio/* video/mp4 video/webm),
            max_entries: 1,
            max_file_size: 5_000_000,
            progress: fn _, entry, socket ->
              save_recording_upload(socket, entry, exam.id, question["id"])
            end
          )
        else
          acc
        end
      end)
    else
      socket
    end
  end

  defp save_recording_upload(socket, entry, exam_id, question_id) do
    if entry.done? do
      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok,
           CaptainHomework.Exams.RecordingAnswers.put(
             socket.assigns.profile.id,
             exam_id,
             question_id,
             path
           )}
        end)

      socket =
        assign(socket,
          recording_questions: MapSet.delete(socket.assigns.recording_questions, question_id)
        )

      case result do
        {:ok, exam} ->
          {:noreply,
           socket
           |> assign(exam: exam, answers: exam.answers, error: nil)
           |> push_event("recording:saved", %{id: question_id, error: nil})}

        {:error, error} ->
          {:noreply,
           socket
           |> assign(error: error)
           |> push_event("recording:saved", %{id: question_id, error: error})}
      end
    else
      {:noreply, socket}
    end
  end

  defp drawing_upload_pending?(uploads) do
    Enum.any?(uploads, fn
      {"drawing-" <> _, upload} -> upload.entries != []
      _ -> false
    end)
  end

  defp drawing_upload_name(exam, question_id), do: "drawing-#{exam.id}-#{question_id}"

  defp configure_drawing_uploads(socket) do
    exam = socket.assigns.exam

    if exam.status == "in_progress" and exam.format == "classic" do
      Enum.reduce(exam.questions, socket, fn question, acc ->
        name = drawing_upload_name(exam, question["id"])

        if question["type"] == "photo" and not Map.has_key?(acc.assigns.uploads, name) do
          allow_upload(acc, name,
            auto_upload: true,
            accept: ~w(.jpg .jpeg .png .webp),
            max_entries: 1,
            max_file_size: 12_000_000,
            progress: fn _name, entry, socket ->
              save_drawing_upload(socket, entry, exam.id, question["id"])
            end
          )
        else
          acc
        end
      end)
    else
      socket
    end
  end

  defp save_drawing_upload(socket, entry, exam_id, question_id) do
    if entry.done? do
      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok,
           CaptainHomework.Exams.PhotoAnswers.put(
             socket.assigns.profile.id,
             exam_id,
             question_id,
             path,
             entry.client_name
           )}
        end)

      case result do
        {:ok, exam} ->
          {:noreply, assign(socket, exam: exam, answers: exam.answers, error: nil)}

        {:error, message} ->
          {:noreply, assign(socket, error: message)}
      end
    else
      {:noreply, socket}
    end
  end

  defp log_upload_progress(name, entry, socket) do
    key = {name, entry.ref}
    bucket = div(entry.progress, 25)
    previous = Map.get(socket.assigns.upload_log_progress, key, -1)

    if bucket != previous do
      Logger.info(
        "document_upload progress kind=#{name} ref=#{entry.ref} bytes=#{entry.client_size} percent=#{entry.progress} done=#{entry.done?}"
      )
    end

    progress = Map.put(socket.assigns.upload_log_progress, key, bucket)
    {:noreply, assign(socket, upload_log_progress: progress)}
  end

  defp consume_uploads_in_selection_order(socket, name, callback) do
    order =
      socket.assigns.uploads[name].entries
      |> Enum.with_index()
      |> Map.new(fn {entry, index} -> {entry.ref, index} end)

    consume_uploaded_entries(socket, name, fn meta, entry ->
      {:ok, result} = callback.(meta, entry)
      {:ok, {Map.fetch!(order, entry.ref), result}}
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp save_uploads(socket, name, lesson, kind) do
    results =
      consume_uploads_in_selection_order(socket, name, fn %{path: path}, entry ->
        if kind == "lesson" and String.downcase(Path.extname(entry.client_name)) == ".pdf" do
          {:ok,
           {:import,
            Resources.create_upload(
              socket.assigns.profile.id,
              lesson.id,
              path,
              entry.client_name,
              "lesson"
            )}}
        else
          {:ok, Uploads.store(path, entry.client_name)}
        end
      end)

    Enum.reduce(results, {socket, []}, fn
      {:import, {:ok, resource}}, {s, ids} ->
        launch_resource(resource)
        {s, ids}

      {:import, {:error, reason}}, {s, ids} ->
        {assign(s, error: AI.message(reason)), ids}

      {:ok, attrs}, {s, ids} ->
        result =
          if kind == "example",
            do: ReferenceExams.add_page(lesson, attrs),
            else: Study.add_page(lesson, Map.put(attrs, :kind, kind))

        case result do
          {:ok, page} ->
            Logger.info(
              "document_upload saved kind=#{kind} page_id=#{page.id} lesson_id=#{lesson.id}"
            )

            if kind == "lesson", do: launch_ocr(page)
            if kind == "example", do: CaptainHomework.ExampleStyles.schedule(page)
            {s, ids ++ [page.id]}

          _ ->
            File.rm(Uploads.path(attrs.storage_key))
            {assign(s, error: "La page n’a pas pu être enregistrée."), ids}
        end

      {:error, reason}, {s, ids} ->
        {assign(s, error: reason), ids}
    end)
  end

  defp launch_resource(resource) do
    Task.Supervisor.start_child(CaptainHomework.Tasks, fn -> Resources.process(resource.id) end)
  end

  defp resource_title(resource) do
    title = String.trim(resource.title || resource.filename || "")
    if String.downcase(title) in ["", "view"], do: "Ressource sans titre", else: title
  end

  defp assign_learning_pages(socket) do
    lesson = socket.assigns.lesson
    kind = if socket.assigns.lesson_tab == "cours", do: "lesson", else: "resource"
    pages = Pages.originals(lesson, kind)
    detail = Enum.find(pages, &(&1.id == socket.assigns.detail_page_id))
    images = if detail, do: Pages.illustrations(lesson, detail), else: []

    unresolved =
      Enum.filter(
        lesson.pages,
        &(&1.kind == "illustration" and &1.association_status == "unresolved" and
            not &1.legacy_hidden)
      )

    imports = Enum.filter(lesson.resources, &(&1.category == kind and &1.status != "ready"))

    socket
    |> assign(
      detail_page: detail,
      unresolved_count: length(unresolved),
      gallery_count: length(pages),
      illustration_count: length(images)
    )
    |> stream(:resources, imports, reset: true)
    |> stream(:learning_pages, indexed_pages(pages), reset: true)
    |> stream(:page_illustrations, indexed_pages(images), reset: true)
    |> stream(:unresolved_illustrations, indexed_pages(unresolved), reset: true)
  end

  defp indexed_pages(pages),
    do:
      Enum.with_index(pages, 1)
      |> Enum.map(fn {page, index} -> Map.put(page, :gallery_index, index) end)

  defp launch_ocr(page) do
    work = fn ->
      CaptainHomework.ProcessingProgress.update(page, 10, "Lecture OCR")

      result =
        try do
          AI.analyze_resource(Uploads.read(page), page.content_type)
        rescue
          _ -> {:error, "Lecture interrompue. Réessaie."}
        end

      attrs =
        case result do
          {:ok, analysis} ->
            Pages.suggest_name(page, analysis["short_title"])
            %{text: analysis["text"] || "", status: "ready", ocr_status: "complete", error: nil}

          {:error, reason} ->
            %{status: "error", error: AI.message(reason)}
        end

      # Never overwrite text that was manually saved while OCR was running.
      Repo.update_all(from(p in Page, where: p.id == ^page.id and p.status == "pending"),
        set: Map.to_list(attrs)
      )

      if updated = Repo.get(Page, page.id) do
        if updated.status == "ready" do
          case CaptainHomework.Catalogues.prepare_page(updated) do
            {:ok, _} -> CaptainHomework.ProcessingProgress.complete(updated)
            _ -> CaptainHomework.ProcessingProgress.clear(updated)
          end
        else
          CaptainHomework.ProcessingProgress.clear(updated)
        end
      end

      Phoenix.PubSub.broadcast(
        CaptainHomework.PubSub,
        "lesson:#{page.lesson_id}",
        :lesson_updated
      )
    end

    if AI.configured?() do
      page
      |> Page.changeset(%{status: "pending", error: nil})
      |> Ecto.Changeset.change(processing_progress: 0, processing_stage: "Lecture OCR")
      |> Repo.update()

      Task.Supervisor.start_child(CaptainHomework.Tasks, work)
    else
      work.()
    end
  end

  defp question_type_groups(types) do
    for {duration, label} <- [
          {"quick", "Rapides"},
          {"medium", "Intermédiaires"},
          {"long", "Longues"}
        ] do
      sorted =
        types
        |> Enum.filter(&(&1.work_duration == duration))
        |> Enum.sort_by(fn type ->
          type.name
          |> String.downcase()
          |> String.normalize(:nfd)
          |> String.replace(~r/\p{Mn}/u, "")
        end)

      {duration, label, sorted}
    end
  end

  defp selected_question_types(params, socket) do
    allowed =
      socket.assigns.available_question_types
      |> Enum.filter(
        &(CaptainHomework.QuestionDefinitions.mode_allowed?(
            &1,
            selected_exam_format(params, socket)
          ) and CaptainHomework.QuestionDefinitions.generation_supported?(&1))
      )
      |> Enum.map(& &1.id)

    if Map.has_key?(params, "question_types") do
      params["question_types"]
      |> List.wrap()
      |> Enum.filter(&(&1 in allowed))
      |> Enum.uniq()
    else
      Enum.filter(socket.assigns.question_types, &(&1 in allowed))
    end
  end

  defp selected_exam_format(params, socket) do
    case params["format"] do
      "flashcard" -> "flashcard"
      "classic" -> "classic"
      _ -> socket.assigns.exam_format
    end
  end

  defp schedule_exam_refresh(socket, exam) do
    if timer = socket.assigns.exam_refresh_timer, do: Process.cancel_timer(timer)

    timer =
      if connected?(socket) and
           (exam.status in ["grading", "generating"] or QuestionRegeneration.running?(exam)),
         do: Process.send_after(self(), :refresh_exam, 2000)

    assign(socket, :exam_refresh_timer, timer)
  end

  defp generation_elapsed_ms(%{
         status: "generating",
         generation_started_at: %DateTime{} = started
       }),
       do: max(DateTime.diff(DateTime.utc_now(), started, :millisecond), 0)

  defp generation_elapsed_ms(_), do: 0

  defp generation_stage_label(nil), do: "Préparation des questions …"

  defp generation_stage_label(stage) do
    label =
      stage
      |> String.replace(~r/^\d+ questions? prêtes? sur \d+ ·\s*/u, "")
      |> String.replace(~r/\s*(?:…|\.\.\.)$/u, "")
      |> String.trim()
      |> String.replace(~r/^correction de /iu, "Ajustement de ")

    label =
      if String.downcase(label) in ["préparation", "préparation en cours"],
        do: "Préparation des questions",
        else: label

    case String.next_grapheme(label) do
      {first, rest} -> String.upcase(first) <> rest <> " …"
      nil -> "Préparation des questions …"
    end
  end

  defp generation_duration(nil), do: "non enregistré"

  defp generation_duration(milliseconds) do
    seconds = max(div(milliseconds + 999, 1000), 1)

    cond do
      seconds < 60 -> "#{seconds} sec"
      seconds < 3600 -> "#{div(seconds, 60)}mn #{rem(seconds, 60)} sec"
      true -> "#{div(seconds, 3600)}h #{div(rem(seconds, 3600), 60)}mn #{rem(seconds, 60)} sec"
    end
  end

  defp date(nil), do: ""
  defp date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp date(date), do: Calendar.strftime(date, "%d/%m/%Y")

  defp number(n) when is_number(n),
    do:
      :erlang.float_to_binary(n * 1.0, decimals: 2)
      |> String.trim_trailing("0")
      |> String.trim_trailing(".")
      |> String.replace(".", ",")

  defp raw_score_label(exam) do
    {earned, total} = Exams.raw_score(exam)
    "#{number(earned)}/#{number(total)}"
  end

  defp score_class(score) when is_number(score) and score >= 16, do: "score-good"
  defp score_class(score) when is_number(score) and score >= 10, do: "score-average"
  defp score_class(_score), do: "score-low"

  defp type_name(%{"type_contract" => %{"name" => name}}, subject)
       when is_binary(name) and name != "",
       do: CaptainHomework.QuestionTemplates.render(name, subject)

  defp type_name(%{"type" => type}, _subject),
    do:
      %{
        "definition" => "Définition",
        "mcq" => "QCM",
        "cloze" => "Texte à trous",
        "reading" => "Compréhension",
        "listening" => "Compréhension orale",
        "long" => "Réponse rédigée",
        "diagram" => "Schéma",
        "photo" => "Dessin en photo",
        "pronunciation" => "Prononciation",
        "ordering" => "Classement chronologique"
      }[type]

  defp readable_text(text), do: Regex.replace(~r/\{\{([^}]+)\}\}/, text, "_____ (\\1) _____")

  defp subject_exam_summary(%{corrected: corrected, unsubmitted: unsubmitted}) do
    case {corrected, unsubmitted} do
      {0, 0} ->
        "0 évaluation"

      {0, count} ->
        count_label(count, "évaluation non rendue", "évaluations non rendues")

      {count, 0} ->
        count_label(count, "évaluation corrigée", "évaluations corrigées")

      {done, pending} ->
        count_label(done, "évaluation corrigée", "évaluations corrigées") <>
          ", " <> count_label(pending, "non rendue", "non rendues")
    end
  end

  defp completed_count(exam, answers),
    do: Enum.count(exam.questions, &(not Exams.blank?(answers[&1["id"]])))

  attr :exam, :any, required: true
  attr :id, :string, required: true

  defp exam_status(assigns) do
    ~H"""
    <span
      :if={@exam.status == "completed"}
      id={@id}
      class={["score-badge", score_class(Exams.round_score(@exam.score))]}
    >
      {number(Exams.round_score(@exam.score))}<small>/20</small>
    </span>
    <span
      :if={@exam.status != "completed"}
      id={@id}
      class={[
        "status-badge",
        @exam.status not in ["grading", "generating", "generation_partial"] && "exam-start-action"
      ]}
    >
      {case @exam.status do
        "grading" -> "Correction…"
        "generating" -> "Préparation…"
        "generation_partial" -> "À compléter"
        _ -> if completed_count(@exam, @exam.answers) == 0, do: "Commencer", else: "Reprendre"
      end}
    </span>
    """
  end

  defp upload_error(:too_large), do: "Image trop volumineuse (12 Mo maximum)."
  defp upload_error(:too_many_files), do: "Trop de fichiers sélectionnés."
  defp upload_error(:not_accepted), do: "Format accepté : JPEG, PNG ou WebP."
  defp upload_error(_), do: "Le transfert a échoué. Réessaie."
  attr :upload, :any, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true

  defp upload_field(assigns) do
    ~H"""
    <div class="upload-area" phx-drop-target={@upload.ref}>
      <label class="upload-label" for={@upload.ref}>
        <.icon name="upload" /><span>{@label}</span> <.live_file_input upload={@upload} />
      </label>
      <div :for={entry <- @upload.entries} class="upload-entry">
        <.live_img_preview :if={String.starts_with?(entry.client_type, "image/")} entry={entry} />
        <.icon :if={!String.starts_with?(entry.client_type, "image/")} name="paper" />
        <span>
          {entry.client_name}
        </span>
        <progress max="100" value={entry.progress} />
        <button
          type="button"
          class="icon-button"
          phx-click="cancel_upload"
          phx-value-name={@name}
          phx-value-ref={entry.ref}
          aria-label="Retirer le fichier"
        >
          <.icon name="close" />
        </button>
        <p :for={error <- upload_errors(@upload, entry)} class="error">{upload_error(error)}</p>
      </div>
      <p :for={error <- upload_errors(@upload)} class="error">{upload_error(error)}</p>
    </div>
    """
  end
end
