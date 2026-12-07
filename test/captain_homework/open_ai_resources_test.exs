defmodule CaptainHomework.OpenAIResourcesTest do
  use CaptainHomework.DataCase, async: false
  import CaptainHomework.Fixtures
  alias CaptainHomework.{Catalogues, Repo, Study, Resources, Uploads}
  alias CaptainHomework.AI.OpenAI

  setup do
    keys = [:uploads_dir, :openai_api_key, :openai_request_options, :ai_provider]
    previous = Map.new(keys, &{&1, Application.fetch_env(:captain_homework, &1)})
    dir = Path.join(System.tmp_dir!(), "catalogue-test-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)
    Application.put_env(:captain_homework, :uploads_dir, dir)
    Application.put_env(:captain_homework, :openai_api_key, "test-only-api-key")
    Application.put_env(:captain_homework, :ai_provider, OpenAI)
    Application.put_env(:captain_homework, :openai_request_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:captain_homework, key, value)
        {key, :error} -> Application.delete_env(:captain_homework, key)
      end)

      File.rm_rf(dir)
    end)

    :ok
  end

  test "grading requests structured language corrections with explanations" do
    e = exam(lesson(profile()))

    annotation = %{
      "field" => "",
      "original" => "chat",
      "replacement" => "chats",
      "occurrence" => 1,
      "explanation" => "Le nom est au pluriel."
    }

    grade = %{
      "id" => "q1",
      "fraction" => 1,
      "feedback" => "Correct.",
      "language_errors" => [annotation]
    }

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)

      schema =
        get_in(body, ["text", "format", "schema", "properties", "grades", "items", "properties"])

      assert get_in(body, ["text", "format", "schema", "properties", "appreciation", "type"]) ==
               "string"

      assert schema["language_errors"]["items"]["properties"]["explanation"]["type"] == "string"
      prompt = get_in(body, ["input", Access.at(0), "content", Access.at(0), "text"])
      assert prompt =~ "indépendamment de la note"

      Req.Test.json(conn, %{
        "status" => "completed",
        "output" => [
          %{
            "content" => [
              %{
                "type" => "output_text",
                "text" => Jason.encode!(%{"grades" => [grade], "appreciation" => "Bon travail."})
              }
            ]
          }
        ]
      })
    end)

    assert {:ok, %{"grades" => [^grade], "appreciation" => "Bon travail."}} = OpenAI.grade(e)
  end

  defp document(count) do
    l = lesson(profile())
    {:ok, resource} = Resources.create_url(l.profile_id, l.id, "https://example.com/course.pdf")
    resource = resource |> Ecto.Changeset.change(status: "ready") |> Repo.update!()

    pages =
      for n <- 1..count do
        key = "#{resource.id}-#{n}.png"
        File.write!(Uploads.path(key), "image #{n}")

        {:ok, page} =
          Study.add_page(l, %{
            resource_id: resource.id,
            kind: "resource",
            status: "ready",
            filename: "page-#{n}.png",
            storage_key: key,
            content_type: "image/png",
            text: "Texte intégral à ne pas renvoyer. " <> String.duplicate("Source #{n}. ", 100),
            document_kind: "activity"
          })

        page
      end

    {Study.get_lesson!(l.profile_id, l.id), resource, pages}
  end

  defp entry(page, attrs \\ %{}) do
    Map.merge(
      %{
        "kind" => "exercise",
        "title" => "La cellule",
        "keywords" => ["cellule"],
        "content" => "Observe la cellule et explique le rôle de la membrane.",
        "source_page_ids" => [page.id],
        "visual_page_ids" => [page.id],
        "usable" => true
      },
      attrs
    )
  end

  defp stub(catalogue, questions \\ []) do
    caller = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      properties = get_in(body, ["text", "format", "schema", "properties"])
      kind = if Map.has_key?(properties, "entries"), do: :catalogue, else: :generation
      send(caller, {kind, body})
      result = if kind == :catalogue, do: catalogue, else: %{"questions" => questions}

      Req.Test.json(conn, %{
        "status" => "completed",
        "output" => [
          %{"content" => [%{"type" => "output_text", "text" => Jason.encode!(result)}]}
        ]
      })
    end)
  end

  test "example styles are cached and their images never enter generation requests" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    File.write!(Uploads.path("style.png"), "original example image")

    {:ok, example} =
      Study.add_page(lesson, %{
        kind: "example",
        filename: "style.png",
        storage_key: "style.png",
        content_type: "image/png"
      })

    profile = %{
      "readable" => true,
      "question_types" => [%{"type" => "mcq", "count" => 4, "points" => 8}],
      "instruction_style" => "concise",
      "grouping" => "by_type",
      "response_length" => "short",
      "numbering" => "numeric"
    }

    caller = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)
      props = get_in(body, ["text", "format", "schema", "properties"])

      result =
        if Map.has_key?(props, "question_types") do
          send(caller, :style_analysis)
          assert Enum.any?(hd(body["input"])["content"], &(&1["type"] == "input_image"))
          profile
        else
          send(caller, :styled_generation)
          content = hd(body["input"])["content"]
          refute Enum.any?(content, &(&1["type"] == "input_image"))
          assert hd(content)["text"] =~ Jason.encode!(profile)
          %{"questions" => []}
        end

      Req.Test.json(conn, %{
        "status" => "completed",
        "output" => [
          %{"content" => [%{"type" => "output_text", "text" => Jason.encode!(result)}]}
        ]
      })
    end)

    assert {:ok, ^profile} = CaptainHomework.ExampleStyles.prepare(example)
    assert_receive :style_analysis

    for _ <- 1..2 do
      assert {:ok, []} = OpenAI.generate(lesson, [source], [example], 2, "", [])
      assert_receive :styled_generation
      refute_received :style_analysis
    end

    saved = Repo.get!(Study.Page, example.id)
    assert saved.style_profile == profile
    assert saved.processing_progress == 100
    assert saved.processing_stage == nil
    File.write!(Uploads.path("style.png"), "replaced example image")
    assert {:ok, ^profile} = CaptainHomework.ExampleStyles.prepare(example)
    assert_receive :style_analysis
    refute Repo.get!(Study.Page, example.id).style_hash == saved.style_hash

    assert {:error, _} =
             CaptainHomework.ExampleStyles.validate(
               Map.put(profile, "lesson_content", "Not allowed")
             )
  end

  defp complete_question(id, type, source, attrs \\ %{}) do
    question(id, type)
    |> Map.merge(%{
      "plan_id" => id,
      "objective" => "Structure #{id}",
      "skill" => "recall",
      "response_effort" => "direct",
      "answer_basis" => "document",
      "expected_elements" => ["membrane #{id}"],
      "source_page_ids" => [source.id],
      "support_id" => "",
      "prompt" => "Nomme la structure #{id}.",
      "text" => "La membrane délimite la cellule.",
      "image_ids" => []
    })
    |> Map.merge(attrs)
  end

  defp response(conn, result) do
    result =
      case result do
        %{"questions" => questions, "supports" => _} when is_list(questions) ->
          Map.put(
            result,
            "questions",
            Map.new(questions, &{&1["id"], Map.drop(&1, ["id", "plan_id"])})
          )

        _ ->
          result
      end

    Req.Test.json(conn, %{
      "status" => "completed",
      "output" => [
        %{"content" => [%{"type" => "output_text", "text" => Jason.encode!(result)}]}
      ]
    })
  end

  defp review(id, attrs \\ %{}) do
    Map.merge(
      %{
        "plan_id" => id,
        "actual_effort" => "direct",
        "actual_basis" => "document",
        "answer_exposed" => true,
        "consistent" => true,
        "reason" => "Conforme"
      },
      attrs
    )
  end

  defp generation_stage(properties) do
    if Map.has_key?(properties, "reviews") do
      :audit
    else
      fields =
        properties["questions"]["properties"] |> Map.values() |> hd() |> Map.fetch!("properties")

      if Map.has_key?(fields, "spec_hash"), do: :construction, else: :plan
    end
  end

  defp specification_result(questions, supports \\ []) do
    %{
      "questions" =>
        Enum.map(questions, fn question ->
          question |> Map.put("task", question["prompt"]) |> Map.delete("prompt")
        end),
      "supports" => supports
    }
  end

  defp construction_result(properties, questions) do
    %{
      "questions" =>
        Map.new(properties["questions"]["properties"], fn {id, schema} ->
          fields = schema["properties"]
          assert Enum.sort(Map.keys(fields)) == ~w(prompt spec_hash spec_id)
          question = Enum.find(questions, &((&1["plan_id"] || &1["id"]) == id))

          {id,
           %{
             "spec_id" => hd(fields["spec_id"]["enum"]),
             "spec_hash" => hd(fields["spec_hash"]["enum"]),
             "prompt" => question["prompt"]
           }}
        end)
    }
  end

  test "planner produces final questions with original images in one call" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source)]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> 0 end})

    plan = %{
      "questions" => [complete_question("q1", "long", source, %{"support_id" => "s1"})],
      "supports" => [
        %{
          "id" => "s1",
          "title" => "Cellule",
          "text" => "",
          "image_ids" => [source.id],
          "image_regions" => [full_frame(source.id)]
        }
      ]
    }

    Req.Test.stub(__MODULE__, fn conn ->
      Agent.update(calls, &(&1 + 1))
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      content = Jason.decode!(raw)["input"] |> hd() |> Map.fetch!("content")
      assert Enum.count(content, &(&1["type"] == "input_image")) == 1
      assert Enum.any?(content, &String.contains?(&1["text"] || "", source.id))
      assert hd(content)["text"] =~ "questions est un OBJET"
      assert hd(content)["text"] =~ "500 × 300"

      props =
        get_in(Jason.decode!(raw), [
          "text",
          "format",
          "schema",
          "properties",
          "questions",
          "properties",
          "q1",
          "properties"
        ])

      nodes = hd(props["diagram"]["anyOf"])["properties"]["nodes"]
      assert "marker" in nodes["items"]["properties"]["shape"]["enum"]
      assert nodes["maxItems"] == 20
      assert nodes["items"]["properties"]["x"]["maximum"] < 500
      assert nodes["items"]["properties"]["y"]["maximum"] < 300
      assert hd(content)["text"] =~ "aucune proportion n’est imposée"
      response(conn, plan)
    end)

    assert {:ok, result} = OpenAI.plan_control(lesson, [source], [], 1, "", [], ["long"])
    assert result["version"] == CaptainHomework.Exams.Plan.version()
    assert {:ok, [question]} = CaptainHomework.Exams.Plan.ready_questions(result)
    assert question["image_ids"] == [source.id]
    assert question["prompt"] == hd(plan["questions"])["prompt"]
    assert Agent.get(calls, & &1) == 1
  end

  test "numerous external exercises do not crowd course knowledge out of the context" do
    {lesson, resource, [source]} = document(1)

    external =
      for n <- 1..30,
          do:
            entry(source, %{
              "title" => "Exercice #{n}",
              "content" => String.duplicate("Texte externe. ", 150),
              "visual_page_ids" => []
            })

    stub(%{"entries" => external})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    course = page(lesson)
    course_entry = entry(course, %{"kind" => "knowledge", "visual_page_ids" => []})
    stub(%{"entries" => [course_entry]})
    assert {:ok, _} = Catalogues.prepare_page(course)
    lesson = Study.get_lesson!(lesson.profile_id, lesson.id)

    assert {:ok, content, [], []} = Catalogues.context(lesson, [source, course], [], 10, "", [])
    selected = Jason.decode!(content)
    assert course_entry in selected["catalogue"]
    assert Enum.any?(selected["catalogue"], &(&1 in external))
    assert selected["source_kinds"][course.id] == "lesson"
    assert selected["source_kinds"][source.id] == "resource"
  end

  test "audit sees only displayed images, diagram and hidden source evidence" do
    {_lesson, _resource, [image, unused]} = document(2)

    q =
      complete_question("q1", "long", image, %{
        "response_effort" => "short",
        "answer_basis" => "knowledge",
        "support_id" => "s1",
        "image_ids" => [image.id],
        "diagram" => %{"shapes" => [%{"id" => "1", "x" => 100, "y" => 20}]}
      })

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)
      assert body["reasoning"] == %{"effort" => "medium"}
      assert body["max_output_tokens"] >= 12_000
      content = body["input"] |> hd() |> Map.fetch!("content")
      prompt = hd(content)["text"]
      assert prompt =~ "Support qui dévoile la réponse"
      assert prompt =~ "Sources justificatives NON VISIBLES"
      assert prompt =~ "Preuve OCR"
      assert prompt =~ "shapes"
      refute prompt =~ "response_effort"
      refute prompt =~ "answer_basis"
      assert Enum.count(content, &(&1["type"] == "input_image")) == 1
      refute Jason.encode!(content) =~ unused.id
      refute prompt =~ "Support inutilisé"
      response(conn, %{"reviews" => [review("q1", %{"actual_effort" => "short"})]})
    end)

    assert {:ok, [], [_]} =
             OpenAI.audit_response_effort([q], %{
               supports: [
                 %{
                   "id" => "s1",
                   "text" => "Support qui dévoile la réponse",
                   "image_ids" => [image.id]
                 },
                 %{"id" => "unused", "text" => "Support inutilisé", "image_ids" => [unused.id]}
               ],
               images: [image, unused],
               source_pages: [%{id: image.id, kind: "lesson", text: "Preuve OCR"}]
             })
  end

  test "generation builds its first contract once and audits without changing its frozen effort" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> [] end})
    draft = complete_question("q1", "reading", source, %{"response_effort" => "short"})

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      props = get_in(Jason.decode!(raw), ["text", "format", "schema", "properties"])
      kind = generation_stage(props)
      Agent.update(calls, &(&1 ++ [kind]))

      result =
        case kind do
          :plan -> specification_result([draft])
          :construction -> construction_result(props, [draft])
          :audit -> %{"reviews" => [review("q1")]}
        end

      response(conn, result)
    end)

    assert {:ok, exam} =
             CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 1, "",
               question_types: question_type_ids(["reading"])
             )

    assert exam.status == "in_progress"
    assert Agent.get(calls, & &1) == [:plan, :construction, :audit]
    assert hd(exam.questions)["prompt"] == draft["prompt"]
    assert hd(exam.questions)["verified_response_effort"] == "direct"
    assert hd(exam.questions)["verified_answer_basis"] == "document"
    assert hd(exam.questions)["response_effort"] == "short"
    assert hd(exam.generation_plan["questions"])["response_effort"] == "short"
  end

  test "different tasks on one shared document survive generation and audit without repair" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> [] end})
    tasks = ["Qui sont les auteurs ?", "Les migrations sont-elles rapides ?"]

    drafts =
      for {task, index} <- Enum.with_index(tasks, 1) do
        complete_question("q#{index}", "reading", source, %{
          "prompt" => "Analyse le document.",
          "text" => task,
          "support_id" => "s1",
          "objective" => task,
          "expected_elements" => [task]
        })
      end

    support = %{
      "id" => "s1",
      "title" => "Les migrations",
      "text" => "Document commun et sa source.",
      "image_ids" => []
    }

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)
      props = get_in(body, ["text", "format", "schema", "properties"])
      kind = generation_stage(props)
      Agent.update(calls, &(&1 ++ [kind]))

      result =
        case kind do
          :plan ->
            specification_result(drafts, [support])

          :construction ->
            construction_result(props, drafts)

          :audit ->
            prompt = hd(hd(body["input"])["content"])["text"]
            for task <- tasks, do: assert(prompt =~ task)
            assert prompt =~ support["text"]
            %{"reviews" => [review("q1"), review("q2")]}
        end

      response(conn, result)
    end)

    assert {:ok, exam} =
             CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 2, "",
               question_types: question_type_ids(["reading"])
             )

    assert exam.status == "in_progress"
    assert Agent.get(calls, & &1) == [:plan, :construction, :audit]
    assert Enum.map(exam.questions, & &1["text"]) == tasks
    assert Enum.all?(exam.questions, &(&1["support_text"] == support["text"]))
  end

  test "question images survive a shared text through planning, audit and persisted snapshots" do
    {lesson, resource, sources} = document(2)
    stub(%{"entries" => Enum.map(sources, &entry/1)})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> [] end})

    drafts =
      for {source, index} <- Enum.with_index(sources, 1) do
        complete_question("q#{index}", "reading", source, %{
          "prompt" => "Observe l’illustration.",
          "text" => "",
          "image_ids" => [source.id],
          "support_id" => "s1"
        })
      end

    support = %{
      "id" => "s1",
      "title" => "Aide vocabulaire",
      "text" => "Aide commune",
      "image_ids" => []
    }

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)
      props = get_in(body, ["text", "format", "schema", "properties"])
      kind = generation_stage(props)
      Agent.update(calls, &(&1 ++ [kind]))
      input = hd(body["input"])["content"]
      assert Enum.count(input, &(&1["type"] == "input_image")) == 2

      result =
        case kind do
          :plan -> specification_result(drafts, [support])
          :construction -> construction_result(props, drafts)
          :audit -> %{"reviews" => [review("q1"), review("q2")]}
        end

      response(conn, result)
    end)

    assert {:ok, exam} =
             CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 2, "",
               question_types: question_type_ids(["reading"])
             )

    assert exam.status == "in_progress"
    assert Agent.get(calls, & &1) == [:plan, :construction, :audit]

    assert Enum.map(exam.generation_plan["questions"], & &1["image_ids"]) ==
             Enum.map(sources, &[&1.id])

    for {q, source} <- Enum.zip(exam.questions, sources) do
      assert q["image_ids"] == [source.id]
      assert q["support_text"] == support["text"]
      assert [%{"source_page_id" => id, "storage_key" => key}] = q["images"]
      assert id == source.id
      assert File.read!(Uploads.path(key)) == Uploads.read(source)
    end
  end

  test "only a rejected question is repaired before the complete control is audited again" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> [] end})
    draft = complete_question("q1", "reading", source)

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)
      props = get_in(body, ["text", "format", "schema", "properties"])
      prompt = hd(hd(body["input"])["content"])["text"]

      kind = generation_stage(props)

      kind =
        if kind == :plan and String.contains?(prompt, "Reprends cette évaluation"),
          do: :repair,
          else: kind

      history = Agent.get_and_update(calls, fn history -> {history, history ++ [kind]} end)

      result =
        case kind do
          :plan ->
            specification_result([draft])

          :construction ->
            corrected =
              if :repair in history,
                do: Map.put(draft, "prompt", "Nomme uniquement la structure."),
                else: draft

            construction_result(props, [corrected])

          :audit ->
            actual = if :repair in history, do: "direct", else: "developed"

            %{
              "reviews" => [
                review("q1", %{
                  "actual_effort" => actual,
                  "consistent" => :repair in history,
                  "reason" => "Le barème exige un élément absent de la consigne"
                })
              ]
            }

          :repair ->
            assert prompt =~ "effort constaté developed"

            specification_result([Map.put(draft, "prompt", "Nomme uniquement la structure.")])
        end

      response(conn, result)
    end)

    assert {:ok, exam} =
             CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 1, "",
               question_types: question_type_ids(["reading"])
             )

    assert exam.status == "in_progress"

    assert Agent.get(calls, & &1) == [
             :plan,
             :construction,
             :audit,
             :repair,
             :construction,
             :audit
           ]

    assert hd(exam.questions)["prompt"] == "Nomme uniquement la structure."
  end

  test "repair transmits only useful images and cannot introduce an unseen candidate" do
    {lesson, _, [visible, needed, unused]} = document(3)

    kept =
      complete_question("q1", "reading", visible, %{
        "image_ids" => [visible.id],
        "answer" => "RETAINED_PRIVATE_ANSWER"
      })

    rejected = complete_question("q2", "reading", needed)
    catalogue = [entry(visible), entry(needed, %{"visual_page_ids" => []}), entry(unused)]

    plan = %{
      "version" => CaptainHomework.Exams.Plan.version(),
      "questions" => [kept, rejected],
      "supports" => [],
      "types" => ["reading"],
      "image_ids" => [visible.id, needed.id, unused.id],
      "context" => Jason.encode!(%{"catalogue" => catalogue, "source_kinds" => %{}})
    }

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      input = Jason.decode!(raw)["input"] |> hd() |> Map.fetch!("content")
      prompt = hd(input)["text"]
      assert Enum.count(input, &(&1["type"] == "input_image")) == 1
      assert prompt =~ kept["prompt"]
      refute prompt =~ "RETAINED_PRIVATE_ANSWER"
      refute prompt =~ unused.id
      response(conn, %{"questions" => [rejected], "supports" => []})
    end)

    assert {:ok, [_], updated} = OpenAI.generate_planned(lesson, plan, [rejected], "", [kept])
    assert hd(updated["questions"]) == kept

    Req.Test.stub(__MODULE__, fn conn ->
      response(conn, %{
        "questions" => [
          Map.merge(rejected, %{
            "image_ids" => [unused.id],
            "image_regions" => [full_frame(unused.id)]
          })
        ],
        "supports" => []
      })
    end)

    assert {:error, reason} = OpenAI.generate_planned(lesson, plan, [rejected], "", [kept])
    assert reason =~ "n’a pas été transmise"
  end

  defp full_frame(id),
    do: %{"image_id" => id, "x" => 0, "y" => 0, "width" => 1000, "height" => 1000}

  for scenario <- [:success, :retry, :legacy] do
    @tag scenario: scenario
    test "an empty task repairs only its slot and preserves nine other questions (#{scenario})",
         %{scenario: scenario} do
      {lesson, resource, [source]} = document(1)
      stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
      assert {:ok, _} = Catalogues.prepare_resource(resource)
      calls = start_supervised!({Agent, fn -> 0 end})
      drafts = for n <- 1..10, do: complete_question("q#{n}", "reading", source)
      third = Enum.at(drafts, 2)
      repair_fails = scenario != :success

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        props = get_in(Jason.decode!(raw), ["text", "format", "schema", "properties"])

        result =
          case generation_stage(props) do
            :plan ->
              n = Agent.get_and_update(calls, &{&1 + 1, &1 + 1})
              slots = props["questions"]["properties"]
              assert slots["q3"]["properties"]["task"]["pattern"] == "\\S"

              if n == 1 do
                assert map_size(slots) == 10
                specification_result(List.replace_at(drafts, 2, Map.put(third, "prompt", "")))
              else
                assert Map.keys(slots) == ["q3"]
                prompt = if repair_fails and n == 2, do: " \n\t", else: third["prompt"]
                specification_result([Map.put(third, "prompt", prompt)])
              end

            :construction ->
              construction_result(props, drafts)

            :audit ->
              %{"reviews" => Enum.map(1..10, &review("q#{&1}"))}
          end

        response(conn, result)
      end)

      assert {:ok, generated} =
               CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 10, "",
                 question_types: question_type_ids(["reading"])
               )

      complete =
        if repair_fails do
          assert generated.status == "generation_partial"
          saved = Repo.get!(Study.Exam, generated.id).generation_plan["rejected_plan"]
          assert length(saved["questions"]) == 10
          assert Map.keys(saved["specification_diagnostics"]) == ["q3"]

          for original <- Enum.reject(drafts, &(&1["id"] == "q3")) do
            retained = Enum.find(saved["questions"], &(&1["id"] == original["id"]))
            assert retained["task"] == original["prompt"]
            assert retained["answer"] == original["answer"]
            assert retained["text"] == original["text"]
          end

          if scenario == :legacy do
            raw = specification_result(List.replace_at(drafts, 2, Map.put(third, "prompt", "")))

            raw =
              Map.update!(
                raw,
                "questions",
                &Map.new(&1, fn q ->
                  {q["id"], Map.drop(q, ["id", "plan_id"])}
                end)
              )

            generated
            |> Ecto.Changeset.change(
              generation_plan: %{
                "build_error" => %{
                  "kind" => "invalid_contract",
                  "stage" => "specification",
                  "details" => %{"ids" => ["q3"], "rejected_response" => raw}
                }
              }
            )
            |> Repo.update!()
          end

          assert {:ok, resumed} =
                   CaptainHomework.Exams.resume_generation(lesson.profile_id, generated.id)

          resumed
        else
          generated
        end

      assert complete.status == "in_progress"
      assert length(complete.questions) == 10
      assert Enum.map(complete.questions, & &1["prompt"]) == Enum.map(drafts, & &1["prompt"])
      assert Agent.get(calls, & &1) == if(repair_fails, do: 3, else: 2)
      assert hd(complete.generation_rejections)["diagnostics"]["q3"] != nil

      if scenario == :success do
        # Later repairs must not reinterpret retained slots' assembled prompt fields.
        assert {:ok, repaired} =
                 OpenAI.repair_exercise_specs(
                   lesson,
                   complete.generation_plan,
                   [third],
                   "",
                   []
                 )

        assert length(repaired["questions"]) == 10
        assert Agent.get(calls, & &1) == 3
      end
    end
  end

  test "invalid specifications stop after one call with a typed terminal error" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    counter = start_supervised!({Agent, fn -> 0 end})

    Req.Test.stub(__MODULE__, fn conn ->
      Agent.update(counter, &(&1 + 1))

      Req.Test.json(conn, %{
        "status" => "completed",
        "output" => [
          %{
            "content" => [
              %{
                "type" => "output_text",
                "text" => Jason.encode!(%{"questions" => [], "supports" => []})
              }
            ]
          }
        ]
      })
    end)

    {:ok, exam} =
      CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 2, "",
        question_types: question_type_ids(["reading"])
      )

    assert Agent.get(counter, & &1) == 1
    assert exam.status == "generation_partial"
    assert exam.questions == []
    assert exam.generation_plan["build_error"]["kind"] == "invalid_contract"
    assert exam.generation_plan["build_error"]["stage"] == "specification"
    assert exam.generation_plan["build_error"]["retryable"] == false
    assert exam.generation_errors == [exam.generation_plan["build_error"]["message"]]
    assert [rejection] = Repo.get!(CaptainHomework.Study.Exam, exam.id).generation_rejections
    assert rejection["stage"] == "specification"
    assert rejection["diagnostics"]["build_error"] == exam.generation_plan["build_error"]
  end

  test "a failed audit resumes saved drafts without paying for another plan" do
    {lesson, resource, [source]} = document(1)
    stub(%{"entries" => [entry(source, %{"visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    calls = start_supervised!({Agent, fn -> %{plans: 0, constructions: 0, audits: 0} end})
    q = complete_question("q1", "reading", source)

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      props = get_in(Jason.decode!(raw), ["text", "format", "schema", "properties"])

      case generation_stage(props) do
        :audit ->
          number =
            Agent.get_and_update(calls, fn state ->
              {state.audits + 1, %{state | audits: state.audits + 1}}
            end)

          if number == 1 do
            conn
            |> Plug.Conn.put_resp_content_type("application/json")
            |> Plug.Conn.send_resp(429, "{}")
          else
            response(conn, %{"reviews" => [review("q1")]})
          end

        :plan ->
          Agent.update(calls, &%{&1 | plans: &1.plans + 1})
          response(conn, specification_result([q]))

        :construction ->
          Agent.update(calls, &%{&1 | constructions: &1.constructions + 1})
          response(conn, construction_result(props, [q]))
      end
    end)

    {:ok, partial} =
      CaptainHomework.Exams.generate(lesson.profile_id, lesson.id, 1, "",
        question_types: question_type_ids(["reading"])
      )

    assert partial.status == "generation_partial"
    assert partial.questions == []
    assert partial.generation_plan["audit_pending"]
    assert hd(partial.generation_plan["pending_drafts"])["prompt"] == q["prompt"]
    {:ok, complete} = CaptainHomework.Exams.resume_generation(lesson.profile_id, partial.id)
    assert complete.status == "in_progress"
    assert Agent.get(calls, & &1) == %{plans: 1, constructions: 1, audits: 2}
    assert hd(complete.questions)["verified_answer_basis"] == "document"
  end

  test "import prepares a persistent catalogue reused by subsequent controls" do
    l = lesson(profile())
    path = Uploads.path("input.png")

    File.write!(
      path,
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aLioAAAAASUVORK5CYII="
      )
    )

    {:ok, resource} = Resources.create_upload(l.profile_id, l.id, path, "fiche.png")
    caller = self()
    Req.Test.set_req_test_to_shared()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      properties = get_in(body, ["text", "format", "schema", "properties"])

      result =
        cond do
          Map.has_key?(properties, "document_kind") ->
            progress = Repo.get!(Study.Resource, resource.id)
            assert progress.processing_progress == 30
            assert progress.processing_stage == "Lecture OCR — 0/1 page"
            send(caller, :ocr)
            %{"text" => "La membrane délimite la cellule.", "document_kind" => "course"}

          Map.has_key?(properties, "entries") ->
            progress = Repo.get!(Study.Resource, resource.id)
            assert progress.processing_progress == 90
            assert progress.processing_stage == "Analyse pédagogique"
            send(caller, :indexed)

            [page] =
              Repo.all(
                from p in Study.Page,
                  where: p.resource_id == ^resource.id and p.kind == "resource"
              )

            %{"entries" => [entry(page)]}

          true ->
            send(caller, :generated)
            %{"questions" => []}
        end

      Req.Test.json(conn, %{
        "status" => "completed",
        "output" => [
          %{"content" => [%{"type" => "output_text", "text" => Jason.encode!(result)}]}
        ]
      })
    end)

    assert {:ok,
            %{
              status: "ready",
              catalogue: %{"entries" => [_]},
              processing_progress: 100,
              processing_stage: nil
            }} =
             Resources.process(resource.id)

    assert_receive :ocr
    assert_receive :indexed
    lesson = Study.get_lesson!(l.profile_id, l.id)
    pages = CaptainHomework.Exams.Illustrations.content_pages(lesson)
    for _ <- 1..2, do: assert({:ok, []} = OpenAI.generate(lesson, pages, [], 1, "", []))
    assert_receive :generated
    assert_receive :generated
    refute_receive :indexed
    refute_receive :ocr
  end

  test "large documents reuse the catalogue and transmit only selected text and visuals" do
    {lesson, resource, [page | _] = pages} = document(25)
    questions = [%{"image_ids" => [page.id]}]
    stub(%{"entries" => [entry(page)]}, questions)
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    assert_receive {:catalogue, index_request}

    assert Enum.all?(
             get_in(index_request, ["input", Access.at(0), "content"]),
             &(&1["type"] == "input_text")
           )

    for _ <- 1..2 do
      assert {:ok, ^questions} = OpenAI.generate(lesson, pages, [], 1, "", [])
      assert_receive {:generation, request}
      input = get_in(request, ["input", Access.at(0), "content"])
      assert length(Enum.filter(input, &(&1["type"] == "input_image"))) == 1
      refute hd(input)["text"] =~ "Texte intégral à ne pas renvoyer"
    end

    refute_receive {:catalogue, _}
    assert Repo.get!(Study.Resource, resource.id).catalogue_hash != nil
  end

  test "edited source invalidates only its catalogue" do
    {lesson, resource, [page]} = document(1)
    stub(%{"entries" => [entry(page)]})
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    assert_receive {:catalogue, _}
    old_hash = Repo.get!(Study.Resource, resource.id).catalogue_hash
    page |> Ecto.Changeset.change(text: "Texte corrigé sur la membrane") |> Repo.update!()
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    assert_receive {:catalogue, _}
    refute Repo.get!(Study.Resource, resource.id).catalogue_hash == old_hash
    assert {:ok, _} = Catalogues.prepare_resource(resource)
    refute_receive {:catalogue, _}
    assert Study.get_lesson!(lesson.profile_id, lesson.id).resources != []
  end

  test "unknown support references are rejected without caching" do
    {_lesson, resource, [page]} = document(1)
    stub(%{"entries" => [entry(page, %{"visual_page_ids" => [Ecto.UUID.generate()]})]})
    assert {:error, _} = Catalogues.prepare_resource(resource)
    assert Repo.get!(Study.Resource, resource.id).catalogue == nil
  end

  test "questions cannot display a source image that was not transmitted" do
    {lesson, _resource, [page, other] = pages} = document(2)
    stub(%{"entries" => [entry(page)]}, [%{"image_ids" => [other.id]}])
    assert {:ok, []} = OpenAI.generate(lesson, pages, [], 1, "", [])
  end

  test "course page catalogues are reused and regenerated after text changes" do
    l = lesson(profile())
    page = page(l)
    stub(%{"entries" => [entry(page, %{"kind" => "knowledge", "visual_page_ids" => []})]})
    assert {:ok, _} = Catalogues.prepare_page(page)
    assert_receive {:catalogue, _}
    assert {:ok, _} = Catalogues.prepare_page(page)
    refute_receive {:catalogue, _}

    page
    |> Ecto.Changeset.change(text: "La cellule est délimitée par la membrane")
    |> Repo.update!()

    assert {:ok, _} = Catalogues.prepare_page(page)
    assert_receive {:catalogue, _}
    assert Repo.get!(Study.Page, page.id).catalogue_hash != nil
  end

  test "concurrent preparation shares one analysis" do
    {_lesson, resource, [page]} = document(1)
    Req.Test.set_req_test_to_shared()
    stub(%{"entries" => [entry(page)]})
    tasks = for _ <- 1..2, do: Task.async(fn -> Catalogues.prepare_resource(resource) end)
    for task <- tasks, do: assert({:ok, _} = Task.await(task))
    assert_receive {:catalogue, _}
    refute_receive {:catalogue, _}
  end

  test "supporting knowledge stays with its exercise and unavailable dependencies are excluded" do
    {lesson, _resource, [exercise_page, fact_page] = pages} = document(2)
    exercise = entry(exercise_page, %{"source_page_ids" => [exercise_page.id, fact_page.id]})

    fact =
      entry(fact_page, %{
        "kind" => "knowledge",
        "content" => "La membrane délimite la cellule.",
        "visual_page_ids" => []
      })

    unavailable = entry(fact_page, %{"title" => "Vidéo non disponible", "usable" => false})
    stub(%{"entries" => [exercise, fact, unavailable]})
    assert {:ok, content, _images, _} = Catalogues.context(lesson, pages, [], 1, "", [])
    selected = Jason.decode!(content)["catalogue"]
    assert exercise in selected
    assert fact in selected
    refute unavailable in selected
  end

  test "compact model page labels are resolved to persistent image identifiers" do
    {_lesson, resource, [page]} = document(1)
    compact = entry(page, %{"source_page_ids" => ["p1"], "visual_page_ids" => ["p1"]})
    stub(%{"entries" => [compact]})
    assert {:ok, %{"entries" => [stored]}} = Catalogues.prepare_resource(resource)
    assert stored["source_page_ids"] == [page.id]
    assert stored["visual_page_ids"] == [page.id]
  end
end
