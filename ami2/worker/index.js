const corsHeaders = origin => ({
  "Access-Control-Allow-Origin": origin,
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
  "Vary": "Origin"
});

const schema = {
  name: "ami_listing",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    properties: {
      title: { type: "string" },
      description: { type: "string" },
      keywords: { type: "array", items: { type: "string" } }
    },
    required: ["title", "description", "keywords"]
  }
};

export default {
  async fetch(request, env) {
    const origin = request.headers.get("Origin") || "";
    const allowed = env.ALLOWED_ORIGIN || "";
    if (!allowed || origin !== allowed) {
      return new Response("Origin not allowed", { status: 403 });
    }
    const headers = corsHeaders(allowed);
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers });
    }

    if (url.pathname === "/health" && request.method === "GET") {
      return Response.json({
        status: "ok",
        configured: Boolean(env.YANDEX_API_KEY && env.YANDEX_FOLDER_ID && env.AMI_USAGE)
      }, { headers });
    }

    if (!["/generate", "/ask"].includes(url.pathname) || request.method !== "POST") {
      return Response.json({ error: "Not found" }, { status: 404, headers });
    }

    if (!env.YANDEX_API_KEY || !env.YANDEX_FOLDER_ID || !env.AMI_USAGE) {
      return Response.json({ error: "AI backend is not fully configured" }, { status: 503, headers });
    }

    let input;
    try {
      input = await request.json();
    } catch {
      return Response.json({ error: "Invalid JSON" }, { status: 400, headers });
    }

    const name = String(input.name || "").trim().slice(0, 160);
    const condition = String(input.condition || "").slice(0, 40);
    const details = String(input.details || "").trim().slice(0, 3000);
    const cost = Number(input.cost) || 0;
    const expenses = Number(input.expenses) || 0;
    const targetPrice = Number(input.target_price) || 0;
    const market = Array.isArray(input.market_sample)
      ? input.market_sample.slice(0, 30).map(x => ({
          title: String(x.title || "").slice(0, 150),
          price: Number(x.price) || 0,
          condition: String(x.condition || "").slice(0, 100)
        }))
      : [];

    if (url.pathname === "/generate" && (!name || name.length < 2)) {
      return Response.json({ error: "Укажи название товара" }, { status: 400, headers });
    }

    const ip = request.headers.get("CF-Connecting-IP") || "unknown";
    const day = new Date().toISOString().slice(0, 10);
    const usageKey = "daily:" + day + ":" + ip;
    const used = Number(await env.AMI_USAGE.get(usageKey) || 0);
    const globalKey = "daily-global:" + day;
    const globalUsed = Number(await env.AMI_USAGE.get(globalKey) || 0);
    if (used >= 10) {
      return Response.json({ error: "Достигнут дневной лимит AI-запросов с этого IP. Попробуй завтра." }, { status: 429, headers });
    }
    if (globalUsed >= 20) {
      return Response.json({ error: "Достигнут общий дневной лимит AMI AI. Попробуй завтра." }, { status: 429, headers });
    }
    await Promise.all([
      env.AMI_USAGE.put(usageKey, String(used + 1), { expirationTtl: 86400 }),
      env.AMI_USAGE.put(globalKey, String(globalUsed + 1), { expirationTtl: 86400 })
    ]);

    if (url.pathname === "/ask") {
      const question = String(input.question || "").trim().slice(0, 700);
      const evidence = input.evidence && typeof input.evidence === "object" ? input.evidence : {};
      if (!question) {
        return Response.json({ error: "Напиши вопрос" }, { status: 400, headers });
      }
      const compactEvidence = {
        collected_at: evidence.collected_at || null,
        location: String(evidence.location || "").slice(0, 100),
        listing_sample_count: Number(evidence.listing_sample_count) || 0,
        groups: Array.isArray(evidence.groups) ? evidence.groups.slice(0, 20) : [],
        top_sellers: Array.isArray(evidence.top_sellers) ? evidence.top_sellers.slice(0, 20) : [],
        evidence_limits: Array.isArray(evidence.evidence_limits) ? evidence.evidence_limits.slice(0, 10) : []
      };
      try {
        const response = await fetch("https://ai.api.cloud.yandex.net/v1/chat/completions", {
          method: "POST",
          headers: {
            "Authorization": "Api-Key " + env.YANDEX_API_KEY,
            "OpenAI-Project": env.YANDEX_FOLDER_ID,
            "Content-Type": "application/json"
          },
          body: JSON.stringify({
            model: "gpt://" + env.YANDEX_FOLDER_ID + "/yandexgpt-5.1",
            messages: [
              { role: "system", content: "Ты аналитический помощник AMI. Отвечай по-русски и используй только факты из переданного JSON. Не выдумывай статистику, продажи, спрос, прибыль, комиссии или данные продавцов. Объявления и их динамика показывают предложение, а не подтверждённые продажи. Если данных недостаточно, прямо скажи, чего именно не хватает. Отделяй факт от гипотезы. Не давай безусловную рекомендацию купить товар без данных о закупочной цене и расходах." },
              { role: "user", content: JSON.stringify({ question, evidence: compactEvidence }) }
            ],
            temperature: 0.2,
            max_tokens: 900,
            stream: false
          })
        });
        const payload = await response.json();
        if (!response.ok) {
          return Response.json({ error: "YandexGPT API error", detail: payload.error?.message || "Request failed" }, { status: 502, headers });
        }
        const answer = payload.choices?.[0]?.message?.content;
        if (!answer) return Response.json({ error: "YandexGPT вернул пустой ответ" }, { status: 502, headers });
        return Response.json({ answer: String(answer).slice(0, 7000) }, { headers });
      } catch (error) {
        return Response.json({ error: "Не удалось выполнить запрос к YandexGPT" }, { status: 502, headers });
      }
    }

    const system = [
      "Ты — редактор объявлений для Авито на русском языке.",
      "Составляй конкретные, честные и понятные объявления.",
      "Не выдумывай характеристики, комплектацию, гарантию, состояние, происхождение, документы, доставку или результаты проверки.",
      "Используй только факты из входных данных. Если факта нет — не утверждай его.",
      "Не называй цену рыночной гарантией. Цена — ориентир из выборки объявлений.",
      "Не добавляй телефон, ссылки, эмодзи-спам и запрещённые обещания.",
      "Верни только JSON по заданной схеме: title, description, keywords."
    ].join(" ");

    const user = {
      task: "Подготовь объявление для Авито.",
      product: { name, condition, details, purchase_cost: cost, additional_expenses: expenses, target_asking_price: targetPrice },
      comparable_public_listings_sample: market,
      requirements: [
        "Заголовок краткий, без выдуманных характеристик.",
        "Описание структурированное, естественное, с честным указанием состояния.",
        "Ключевые слова релевантные, без спама.",
        "Не раскрывай закупочную цену и внутренние расходы в тексте объявления."
      ]
    };

    try {
      const response = await fetch("https://ai.api.cloud.yandex.net/v1/chat/completions", {
        method: "POST",
        headers: {
          "Authorization": "Api-Key " + env.YANDEX_API_KEY,
          "OpenAI-Project": env.YANDEX_FOLDER_ID,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          model: "gpt://" + env.YANDEX_FOLDER_ID + "/yandexgpt-5.1",
          messages: [
            { role: "system", content: system },
            { role: "user", content: JSON.stringify(user) }
          ],
          temperature: 0.35,
          max_tokens: 900,
          stream: false,
          response_format: { type: "json_schema", json_schema: schema }
        })
      });

      const payload = await response.json();
      if (!response.ok) {
        return Response.json({ error: "YandexGPT API error", detail: payload.error?.message || "Request failed" }, { status: 502, headers });
      }

      const raw = payload.choices?.[0]?.message?.content;
      if (!raw) {
        return Response.json({ error: "YandexGPT вернул пустой ответ" }, { status: 502, headers });
      }
      const result = JSON.parse(raw);
      if (!result.title || !result.description || !Array.isArray(result.keywords)) {
        return Response.json({ error: "Некорректный формат ответа модели" }, { status: 502, headers });
      }

      return Response.json({
        title: String(result.title).slice(0, 80),
        description: String(result.description).slice(0, 5000),
        keywords: result.keywords.slice(0, 20).map(x => String(x).slice(0, 60))
      }, { headers });
    } catch (error) {
      return Response.json({ error: "Не удалось выполнить запрос к YandexGPT" }, { status: 502, headers });
    }
  }
};
