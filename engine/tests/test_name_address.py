"""Имена по обращениям без модели: кто к кому обратился и кто ответил."""
from __future__ import annotations

from test_speaker_context import turn
from mostik_engine.name_address import People, clues, events
from mostik_engine.name_evidence import decide

A, B = "Собеседник 1", "Собеседник 2"
PEOPLE = ["Ксения Орлова", "Тимур Белов"]


def dialog(*lines):
    return [turn(i, label, text) for i, (label, text) in enumerate(lines)]


def named(turns, invited=(), own=("Олег Петров",)):
    return {k: v.name for k, v in decide(clues(turns, invited=invited, own=own), attendees=invited, own=own).named.items()}


def kinds(text, people=PEOPLE):
    return [(e.person, e.kind) for e in events(dialog(("Я", text)), People(people))]


def test_addresses_and_mentions():
    assert kinds("Ксюш, а у тебя что по срокам?") == [("Ксения Орлова", "ask")]
    assert kinds("Спасибо, Тимур. Идём дальше.") == [("Тимур Белов", "thanks")]
    assert kinds("Привет, Ксюша!") == [("Ксения Орлова", "greet")]
    assert kinds("Меня зовут Тимур, я из платформы.") == [("Тимур Белов", "intro")]
    assert kinds("Hi, Michelle! How are you?", ["Michelle Smith"]) == [("Michelle Smith", "greet")]
    for text in ("Тимур говорил, что можно быстрее.", "У Ксюши спроси.", "Тимур, Ксюша и я поедем.",
                 "Ксюша, которая из маркетинга, уже всё сделала.", "Это сделал Тимур.", "ксюш, а у тебя?",
                 "Мария, а ты как думаешь?"):
        assert kinds(text) == [], text


def test_name_must_follow_the_introduction_at_once():
    john = ["John Smith"]
    assert kinds("Hi all, I'm John from sales.", john) == [("John Smith", "intro")]
    assert kinds("This is John Smith from sales.", john) == [("John Smith", "intro")]
    for text in ("I am working with John.", "I'm meeting John tomorrow.", "I am not John.", "This is what John from sales said."):
        assert kinds(text, john) == [], text


def test_names_same_first_name_or_other_surname_are_not_guessed():
    people = ["Мария Иванова", "Мария Смирнова"]
    assert kinds("Маш, что скажешь?", people) == []
    assert kinds("Мария Смирнова, что скажешь?", people) == [("Мария Смирнова", "ask")]
    assert kinds("Мария Котова, что скажешь?", ["Мария Иванова"]) == []


def test_latin_invitee_in_russian_speech():
    assert kinds("Ксюш, а у тебя что?", ["Ksenia Orlova"]) == [("Ksenia Orlova", "ask")]


def test_one_on_one():
    turns = dialog(("Я", "Привет, Ксюш! Как дела?"), (A, "Привет, Олег. Всё хорошо."), (A, "Начнём?"))
    assert named(turns, PEOPLE) == {A: "Ксения Орлова"}
    # Календаря нет: одного обращения мало, двух хватает.
    assert named(turns) == {}
    assert named([*turns, *dialog(("Я", "Ксюш, а по срокам что?"), (A, "Две недели."))]) == {A: "Ксюша"}


def test_group_needs_two_addresses():
    first = [("Я", "Ксюш, а у тебя что по срокам?"), (B, "Две недели."), (A, "У меня быстрее.")]
    assert named(dialog(*first), PEOPLE) == {}
    assert named(dialog(*first, ("Я", "Спасибо, понятно."), (A, "Ксюш, а тесты?"), (B, "Тоже готовы.")), PEOPLE) == {
        B: "Ксения Орлова"}


def test_twice_in_one_turn_is_one_address():
    turns = dialog((A, "Угу."), ("Я", "Ксюш, привет. Ксюш, что по срокам?"), (B, "Две недели."))
    assert named(turns, PEOPLE) == {}


def test_own_name_is_never_given_to_others():
    turns = dialog((A, "Олег, что скажешь?"), ("Я", "Согласен."), (A, "Олег, а сроки?"), (B, "Не знаю."))
    assert named(turns, PEOPLE) == {}


def test_calendar_name_is_challenged_by_another_name_in_speech():
    from mostik_engine.name_evidence import evidence

    turns = dialog(("Я", "Вероника, привет!"), (A, "Привет."), ("Я", "Вероника, что по срокам?"), (A, "Две недели."))
    items = [evidence(A, "Тимур Белов", "calendar"), *clues(turns, invited=["Тимур Белов"], own=["Олег Петров"])]
    decision = decide(items, attendees=["Тимур Белов"], own=["Олег Петров"])
    assert decision.named == {} and set(decision.hints[A]) == {"Вероника", "Тимур Белов"}
