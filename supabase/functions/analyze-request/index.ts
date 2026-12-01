const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return Response.json(
      { error: "Método no permitido" },
      { status: 405, headers: corsHeaders },
    );
  }

  try {
    const body = await req.json();

    const firstName = body.first_name;
    const service = body.service;
    const message = body.message;

    if (
      typeof message !== "string" ||
      message.trim().length < 3 ||
      message.length > 3000
    ) {
      return Response.json(
        { error: "El mensaje debe tener entre 3 y 3000 caracteres" },
        { status: 400, headers: corsHeaders },
      );
    }

    if (typeof service !== "string" || !service.trim()) {
      return Response.json(
        { error: "El servicio es obligatorio" },
        { status: 400, headers: corsHeaders },
      );
    }

    // Obtener la clave de Gemini desde los secretos de Supabase
    const apiKey = Deno.env.get("GEMINI_API_KEY");

    if (!apiKey) {
      throw new Error("Falta configurar GEMINI_API_KEY");
    }

    const prompt = `
      Eres un asistente especializado en gestión de solicitudes
      para pequeños negocios.

      Analiza la solicitud del cliente y devuelve exclusivamente
      un objeto JSON válido con estos campos:

      - summary: resumen breve de la solicitud.
      - priority: Baja, Media o Alta.
      - category: categoría de la consulta.
      - reason: explicación breve de la prioridad.
      - suggested_reply: respuesta profesional sugerida para el cliente.

      No inventes información.
      No realices diagnósticos médicos.
      No afirmes que una cita está confirmada.
      Si faltan datos, indícalo en el resumen.

      Nombre del cliente: ${firstName || "No indicado"}
      Servicio solicitado: ${service}
      Mensaje del cliente: ${message}
    `;

    // Enviar la solicitud a Gemini
    const geminiResponse = await fetch(
      "https://generativelanguage.googleapis.com/v1beta/interactions",
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": apiKey,
        },
        body: JSON.stringify({
          model: "gemini-3-flash-preview",
          input: [
            {
              type: "user_input",
              content: prompt,
            },
          ],
          store: false,
        }),
      },
    );

    if (!geminiResponse.ok) {
      const errorData = await geminiResponse.text();
      console.error("Error de Gemini:", errorData);

      return Response.json(
        { error: "No se ha podido analizar la solicitud con IA" },
        { status: 502, headers: corsHeaders },
      );
    }

    const result = await geminiResponse.json();

    // Extraer el texto generado por Gemini
    const outputText = result.steps
      ?.filter((step: { type: string }) => step.type === "model_output")
      .flatMap((step: { content?: Array<{ type: string; text?: string }> }) =>
        step.content ?? []
      )
      .find((content: { type: string }) => content.type === "text")
      ?.text;

    if (!outputText) {
      throw new Error("Gemini no ha devuelto ningún resultado");
    }

    const cleanedOutput = outputText
      .trim()
      .replace(/^```(?:json)?\s*/i, '')
      .replace(/\s*```$/, '')
      .trim();

    const jsonStart = cleanedOutput.indexOf('{');
    const jsonEnd = cleanedOutput.lastIndexOf('}');

    if (jsonStart === -1 || jsonEnd === -1) {
      throw new Error('Gemini no ha devuelto un JSON válido');
    }

    const analysis = JSON.parse(
      cleanedOutput.slice(jsonStart, jsonEnd + 1)
    );

    // Devolver el análisis a BizFlow
    return Response.json(
      {
        success: true,
        analysis,
      },
      { headers: corsHeaders },
    );
  } catch (error) {
    console.error("Error en analyze-request:", error);

    return Response.json(
      { error: "Error interno al analizar la solicitud" },
      { status: 500, headers: corsHeaders },
    );
  }
});
