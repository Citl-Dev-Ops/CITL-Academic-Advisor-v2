# Academic Planner Modelfile Strategy

Use [`ollama/Modelfile.academic-planner`](../ollama/Modelfile.academic-planner) as the reusable policy layer.

## Graft To Newer Models
1. Copy `Modelfile.academic-planner` to a new file.
2. Change only the `FROM` line to your target model, for example:
   - `FROM qwen2.5:14b-instruct`
   - `FROM llama3.1:8b`
   - `FROM mistral:7b-instruct`
3. Keep the same `SYSTEM` policy so behavior stays stable across model upgrades.
4. Build with Ollama:
   - `ollama create rtc-planner:<tag> -f .\ollama\Modelfile.academic-planner`
5. In the UI, set the model tag in Advisor Chat and verify output quality on known transcript/program test cases.

## Reliability Checklist
- Test `&`-style course matching (`ENGL&101` vs `ENGL 101`).
- Test item-number extraction behavior.
- Test full-time, part-time, and casual pace plans.
- Confirm that when rules are missing, the model asks for missing evidence instead of guessing.
