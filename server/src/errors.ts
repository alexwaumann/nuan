/** Error carrying an HTTP status; route handlers turn it into `{ error }` with that status. */
export class HttpError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}
