use std::cell::RefCell;

use super::*;

fn transcript(texts: &[&str]) -> ChatTranscript {
    ChatTranscript::new(
        texts
            .iter()
            .enumerate()
            .map(|(index, text)| ChatLine {
                number: index + 1,
                start_ms: index as u64 * 5_000,
                speaker: if index % 2 == 0 { "You" } else { "Them" }.into(),
                text: (*text).into(),
            })
            .collect(),
    )
}

const SHORT: &[&str] = &[
    "Let's look at the launch plan for the beta.",
    "The budget for the launch is twelve thousand euros.",
    "Sam will send the press kit on Monday.",
];

/// A stand-in for Apple's model: reads through the tools as the real one
/// does, then returns canned claims.
struct Fake {
    context: usize,
    reads: Box<dyn Fn(&Reader)>,
    claims: Vec<Claim>,
    error: Option<GenerationError>,
    prompts: RefCell<Vec<(String, String)>>,
}

impl Fake {
    fn new(claims: Vec<Claim>) -> Self {
        Self {
            context: 4_096,
            reads: Box::new(|_| {}),
            claims,
            error: None,
            prompts: RefCell::default(),
        }
    }
}

impl ChatModel for Fake {
    fn context_tokens(&self) -> usize {
        self.context
    }

    fn answer(
        &self,
        instructions: &str,
        prompt: &str,
        reader: Arc<Reader>,
    ) -> Result<Vec<Claim>, GenerationError> {
        self.prompts
            .borrow_mut()
            .push((instructions.to_owned(), prompt.to_owned()));
        (self.reads)(&reader);
        match &self.error {
            Some(error) => Err(error.clone()),
            None => Ok(self.claims.clone()),
        }
    }
}

fn claim(text: &str, lines: &[i64]) -> Claim {
    Claim {
        text: text.into(),
        lines: lines.to_vec(),
    }
}

fn sentence(text: &str, lines: &[usize]) -> Sentence {
    Sentence {
        text: text.into(),
        lines: lines.to_vec(),
    }
}

#[test]
fn lines_are_numbered_timed_and_found_by_the_meeting_search() {
    let transcript = transcript(SHORT);
    assert_eq!(
        transcript.line(2).unwrap().rendered(),
        "L2 [00:05] Them: The budget for the launch is twelve thousand euros."
    );
    assert!(transcript.line(0).is_none());
    assert!(transcript.line(4).is_none());
    assert_eq!(transcript.search("What is the budget?", 5)[0].number, 2);
    assert_eq!(transcript.search("press kit", 5)[0].number, 3);
    assert!(transcript.search("?!", 5).is_empty());
}

#[test]
fn chinese_counts_a_token_a_character() {
    assert_eq!(tokens("我们下周发布"), 6);
    assert_eq!(tokens("We ship it"), 4);
    assert!(tokens("预算是一万二千欧元") > tokens("The budget is"));
}

#[test]
fn an_answer_keeps_only_sentences_citing_lines_the_model_was_shown() {
    let shown = BTreeSet::from([2, 3]);
    let answer = Answer::verified(
        vec![
            claim("The budget is  twelve thousand euros.", &[2, 2]),
            claim("Sam sends the kit.", &[3, 9, -1]),
            claim("The launch moved to May.", &[]),
            claim("Made up from an unread line.", &[1]),
            claim("  ", &[2]),
        ],
        &shown,
        3,
    );
    assert_eq!(
        answer,
        Answer {
            sentences: vec![
                sentence("The budget is twelve thousand euros.", &[2]),
                sentence("Sam sends the kit.", &[3]),
            ],
            dropped: 2,
        }
    );
}

#[test]
fn a_short_meeting_is_read_whole() {
    let model = Fake::new(vec![
        claim("Twelve thousand euros.", &[2]),
        claim("Nothing backs this.", &[7]),
    ]);
    let outcome = ask(&model, transcript(SHORT), "  What's the budget? ");
    assert_eq!(
        outcome,
        Outcome::Answered(Answer {
            sentences: vec![sentence("Twelve thousand euros.", &[2])],
            dropped: 1,
        })
    );
    let (instructions, prompt) = &model.prompts.borrow()[0];
    assert!(instructions.contains("The whole transcript is in the prompt."));
    assert!(prompt.contains("L3 [00:10] You: Sam will send the press kit on Monday."));
    assert!(prompt.ends_with("Question: What's the budget?"));
}

#[test]
fn a_long_meeting_is_read_through_tools_and_only_what_they_returned_is_cited() {
    let mut texts = (1..=400)
        .map(|n| format!("Line {n} about the roadmap and the hiring plan for next quarter."))
        .collect::<Vec<_>>();
    texts.push("The budget is twelve thousand euros.".into());
    let texts = texts.iter().map(String::as_str).collect::<Vec<_>>();
    let mut model = Fake::new(vec![
        claim("Twelve thousand euros.", &[401]),
        claim("Roadmap.", &[11, 200]),
        claim("Never read.", &[200]),
    ]);
    model.reads = Box::new(|reader| {
        assert!(reader.search("budget").starts_with("L401 "));
        reader.read(11, 10);
    });
    let outcome = ask(&model, transcript(&texts), "What's the budget?");
    assert_eq!(
        outcome,
        Outcome::Answered(Answer {
            sentences: vec![
                sentence("Twelve thousand euros.", &[401]),
                sentence("Roadmap.", &[11]),
            ],
            dropped: 1,
        })
    );
    let (instructions, prompt) = &model.prompts.borrow()[0];
    assert!(instructions.contains("searchMeeting"));
    assert!(prompt.contains("The meeting has lines L1 to L401."));
    assert!(!prompt.contains("Line 1 about"));
}

#[test]
fn tools_stop_giving_lines_when_the_budget_is_spent() {
    let texts = (1..=300)
        .map(|n| format!("Line {n} of a long talk about the plan."))
        .collect::<Vec<_>>();
    let texts = texts.iter().map(String::as_str).collect::<Vec<_>>();
    let budget = Budget::new(4_096, 400);
    assert_eq!(
        budget.readable,
        4_096 - 400 - ANSWER_TOKENS - TOOL_SCHEMA_TOKENS
    );
    assert_eq!(budget.per_call(), MAX_CALL_TOKENS);
    let reader = Reader::new(transcript(&texts), budget);
    assert!(reader.inline().is_none());
    let mut calls = 0;
    while reader.read(1, 300) != SPENT {
        calls += 1;
        assert!(reader.spent() <= budget.readable);
        assert!(calls < 20);
    }
    assert!(calls >= 3, "one call never takes the whole budget");
    let shown = reader.shown().len();
    assert!(shown > 0);
    assert_eq!(reader.search("plan"), SPENT);
    assert_eq!(reader.shown().len(), shown);
    assert_eq!(reader.read(500, 400), "The meeting has lines L1 to L300.");
}

#[test]
fn the_budget_falls_back_to_the_documented_window_and_never_underflows() {
    assert_eq!(Budget::new(0, 100), Budget::new(4_096, 100));
    assert_eq!(Budget::new(1_000, 900).readable, 0);
    let chinese = vec!["我们下周发布测试版本并通知所有用户。"; 40];
    let latin = vec!["We will ship the beta next week."; 40];
    let budget = Budget::new(1_900, 300);
    assert!(Reader::new(transcript(&latin), budget).inline().is_some());
    assert!(
        Reader::new(transcript(&chinese), budget).inline().is_none(),
        "the same lines in Chinese cost far more"
    );
}

#[test]
fn no_backed_sentence_means_the_meeting_doesnt_say_and_errors_are_kept() {
    let mut model = Fake::new(vec![claim("Probably in May.", &[])]);
    assert_eq!(
        ask(&model, transcript(SHORT), "When is the launch?"),
        Outcome::NotFound { dropped: 1 }
    );
    model.error = Some(GenerationError::ContextWindow);
    assert_eq!(
        ask(&model, transcript(SHORT), "When is the launch?"),
        Outcome::Failed(GenerationError::ContextWindow)
    );
    assert_eq!(
        ask(&model, transcript(SHORT), " ? "),
        Outcome::NotFound { dropped: 0 }
    );
    assert_eq!(
        ask(&model, ChatTranscript::default(), "When?"),
        Outcome::NotFound { dropped: 0 }
    );
    assert_eq!(model.prompts.borrow().len(), 2);
}

/// The real model on this Mac, inline and through the tools. Run by hand:
/// `cargo test --locked --bin hushrelay -- --ignored meeting::chat::tests::apple`.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "needs Apple Intelligence on this Mac"]
fn apple_intelligence_answers_with_citations_inline_and_through_tools() {
    let availability = crate::apple_intelligence::availability();
    assert!(availability.is_available(), "{availability:?}");
    let short = ask(
        &AppleChat,
        transcript(SHORT),
        "What is the budget for the launch?",
    );
    eprintln!("inline: {short:?}");
    let Outcome::Answered(answer) = short else {
        panic!("{short:?}")
    };
    assert!(answer.sentences.iter().any(|s| s.lines.contains(&2)));

    let mut texts = (1..=400)
        .map(|n| format!("Item {n}: we reviewed the roadmap and the hiring plan for next quarter."))
        .collect::<Vec<_>>();
    texts.insert(
        250,
        "Priya said the launch budget is twelve thousand euros.".into(),
    );
    let texts = texts.iter().map(String::as_str).collect::<Vec<_>>();
    let long = ask(
        &AppleChat,
        transcript(&texts),
        "What did Priya say the budget is?",
    );
    eprintln!("tools: {long:?}");
    let Outcome::Answered(answer) = long else {
        panic!("{long:?}")
    };
    assert!(answer.sentences.iter().any(|s| s.lines.contains(&251)));
}
