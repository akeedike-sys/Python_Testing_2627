from urllib.parse import quote

from locust import HttpUser, between, task

LOGIN_EMAIL = "loadtest@example.com"
CLUB_NAME = "Load Test Club"
COMPETITION_NAME = "Load Test Festival"
BOOK_PATH = "/book/{}/{}".format(
    quote(COMPETITION_NAME),
    quote(CLUB_NAME),
)


def login(user):
    with user.client.post(
        "/showSummary",
        data={"email": LOGIN_EMAIL},
        allow_redirects=False,
        name="POST /showSummary (login)",
        catch_response=True,
    ) as response:
        if response.status_code == 200:
            response.success()
        else:
            response.failure(
                "login failed: {} {}".format(
                    response.status_code,
                    response.text[:200],
                )
            )


class PublicUser(HttpUser):
    wait_time = between(1, 3)

    @task(1)
    def home(self):
        with self.client.get(
            "/",
            name="GET /",
            catch_response=True,
        ) as response:
            if response.status_code == 200:
                response.success()
            else:
                response.failure("status {}".format(response.status_code))

    @task(2)
    def leaderboard(self):
        with self.client.get(
            "/points",
            name="GET /points",
            catch_response=True,
        ) as response:
            if response.status_code == 200:
                response.success()
            else:
                response.failure("status {}".format(response.status_code))


class AuthUser(HttpUser):
    wait_time = between(1, 3)

    def on_start(self):
        login(self)

    @task(3)
    def consult_booking_page(self):
        with self.client.get(
            BOOK_PATH,
            name="GET /book/<competition>/<club>",
            allow_redirects=False,
            catch_response=True,
        ) as response:
            if response.status_code == 200:
                response.success()
            else:
                response.failure("status {}".format(response.status_code))

    @task(1)
    def leaderboard(self):
        with self.client.get(
            "/points",
            name="GET /points",
            catch_response=True,
        ) as response:
            if response.status_code == 200:
                response.success()
            else:
                response.failure("status {}".format(response.status_code))


class BookingUser(HttpUser):
    wait_time = between(1, 3)

    def on_start(self):
        login(self)

    @task(1)
    def reserve_one_place(self):
        with self.client.post(
            "/purchasePlaces",
            data={
                "competition": COMPETITION_NAME,
                "club": CLUB_NAME,
                "places": "1",
            },
            allow_redirects=False,
            name="POST /purchasePlaces",
            catch_response=True,
        ) as response:
            if response.status_code == 200:
                response.success()
            else:
                response.failure(
                    "reservation rejected: {}".format(response.status_code)
                )
