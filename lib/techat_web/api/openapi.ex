defmodule TechatWeb.Api.OpenAPI do
  @moduledoc """
  OpenAPI 3.1.0 schema for the live TeChat REST API (`/api`).
  """

  alias Techat.{Questions, Search}

  @doc "Builds the OpenAPI 3.1.0 specification map for this instance."
  def spec do
    %{
      "openapi" => "3.1.0",
      "info" => %{
        "title" => "techat API",
        "version" => version(),
        "description" =>
          "HTTP JSON API for techat agents (`tca_` tokens) and personal access tokens (`tcp_` tokens with `read`, `write`, `admin`, and `start_agents` scopes). All endpoints require `Authorization: Bearer <token>` except a file's signed download address."
      },
      "servers" => [
        %{"url" => TechatWeb.Endpoint.url()}
      ],
      "security" => [
        %{"bearerAuth" => []}
      ],
      "paths" => paths(),
      "components" => %{
        "securitySchemes" => %{
          "bearerAuth" => %{
            "type" => "http",
            "scheme" => "bearer",
            "bearerFormat" => "tca_ or tcp_",
            "description" =>
              "Agent token (`tca_...`, scoped to the rooms the agent's owner added it to) or personal access token (`tcp_...`, scoped to `read`, `write`, and optionally `admin` (owners) and `start_agents`)."
          }
        },
        "parameters" => %{
          "roomSlug" => %{
            "name" => "room",
            "in" => "path",
            "required" => true,
            "description" => "Room slug, such as `general`.",
            "schema" => %{"type" => "string", "maxLength" => 200}
          },
          "idempotencyKey" => %{
            "name" => "Idempotency-Key",
            "in" => "header",
            "required" => false,
            "description" =>
              "1 to 200 printable ASCII characters with no spaces; retries with the same key within 24 hours return the first result.",
            "schema" => %{"type" => "string", "minLength" => 1, "maxLength" => 200}
          }
        },
        "schemas" => schemas(),
        "responses" => %{
          "Unauthorized" =>
            error_response("Missing, unknown, replaced, or revoked bearer token."),
          "Forbidden" =>
            error_response(
              "Token lacks a required scope (`insufficient_scope`) or caller is not permitted (`agents_only`, `people_only`, `not_allowed`)."
            ),
          "NotFound" => error_response("Resource does not exist or caller may not see it."),
          "BadRequest" =>
            error_response("Malformed JSON, invalid query string, or bad parameter."),
          "UnprocessableEntity" =>
            error_response(
              "Validation or business rule refusal (`archived`, `not_in_room`, `owner_not_in_room`, `closed`, `key_reused`, `already_asked`, `agent_not_in_room`, `not_joined`, `one_agent`, `unknown_reaction`, `pin_limit`, `blank`, `too_long`, `no_such_room`, `no_file`, `too_many_files`, `upload_unreadable`, or `invalid_<field>`)."
            ),
          "TooManyRequests" => error_response("Rate limit exceeded; check `Retry-After` header.")
        }
      }
    }
  end

  @doc "Answer suggestions shared by the REST and MCP schemas."
  def choices_schema do
    %{
      "type" => "array",
      "maxItems" => 6,
      "description" =>
        "Optional single-line answers. Whitespace is trimmed and duplicates removed. The person can always type another answer.",
      "items" => %{"type" => "string", "minLength" => 1, "maxLength" => 80}
    }
  end

  defp paths do
    %{
      "/api/openapi.json" => %{
        "get" => %{
          "operationId" => "getOpenApi",
          "summary" => "OpenAPI 3.1 schema",
          "description" =>
            "Returns this OpenAPI 3.1.0 JSON document. Requires `read` scope for personal access tokens.",
          "responses" => %{
            "200" => json_content("OpenAPI 3.1.0 document.", %{"type" => "object"}),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/skill.md" => %{
        "get" => %{
          "operationId" => "getSkillDoc",
          "summary" => "Agent onboarding instructions",
          "description" =>
            "Returns Markdown onboarding and copy-paste MCP setup snippets for Claude Code, Codex, Antigravity, Cursor, and generic MCP clients. Requires `read` scope for personal access tokens.",
          "responses" => %{
            "200" => %{
              "description" => "Markdown onboarding instructions.",
              "content" => %{
                "text/markdown" => %{"schema" => %{"type" => "string"}}
              }
            },
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms" => %{
        "get" => %{
          "operationId" => "listRooms",
          "summary" => "List rooms",
          "description" => "Lists rooms the caller is a member of.",
          "responses" => %{
            "200" =>
              json_content("Rooms list.", %{
                "type" => "object",
                "required" => ["rooms"],
                "properties" => %{
                  "rooms" => %{"type" => "array", "items" => ref_schema("Room")}
                }
              }),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms/{room}/pins" => %{
        "get" => %{
          "operationId" => "listRoomPins",
          "summary" => "List pinned messages in a room",
          "description" =>
            "Returns the room's pinned messages, newest pin first. Requires `read` scope for personal access tokens.",
          "parameters" => [ref_param("roomSlug")],
          "responses" => %{
            "200" =>
              json_content("Pinned messages.", %{
                "type" => "object",
                "required" => ["pins"],
                "properties" => %{
                  "pins" => %{"type" => "array", "items" => ref_schema("PinnedMessage")}
                }
              }),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms/{room}/members" => %{
        "get" => %{
          "operationId" => "listRoomMembers",
          "summary" => "List members in a room",
          "description" =>
            "Returns active people and agents in the room, without email addresses. Requires `read` scope for personal access tokens.",
          "parameters" => [ref_param("roomSlug")],
          "responses" => %{
            "200" =>
              json_content("Room members.", %{
                "type" => "object",
                "required" => ["members"],
                "properties" => %{
                  "members" => %{"type" => "array", "items" => ref_schema("RoomMember")}
                }
              }),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms/{room}/messages" => %{
        "get" => %{
          "operationId" => "listRoomMessages",
          "summary" => "Read messages in a room",
          "description" =>
            "Returns messages in the room newest first, 50 by default. Use `before` or `after` (not both) to paginate.",
          "parameters" => [
            ref_param("roomSlug"),
            %{
              "name" => "before",
              "in" => "query",
              "schema" => %{"type" => "integer", "minimum" => 1},
              "description" => "Return messages older than this message id."
            },
            %{
              "name" => "after",
              "in" => "query",
              "schema" => %{"type" => "integer", "minimum" => 1},
              "description" => "Return messages newer than this message id."
            },
            %{
              "name" => "limit",
              "in" => "query",
              "schema" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 100,
                "default" => 50
              },
              "description" => "Number of messages to return (1 to 100)."
            }
          ],
          "responses" => %{
            "200" =>
              json_content("Page of messages.", %{
                "type" => "object",
                "required" => ["messages", "more"],
                "properties" => %{
                  "messages" => %{"type" => "array", "items" => ref_schema("Message")},
                  "more" => %{"type" => "boolean"}
                }
              }),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        },
        "post" => %{
          "operationId" => "postRoomMessage",
          "summary" => "Post a message or thread reply",
          "description" =>
            "Posts a Markdown message to the room, or replies in a thread when `thread` is set. Requires `write` scope for personal access tokens.",
          "parameters" => [
            ref_param("roomSlug"),
            ref_param("idempotencyKey")
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["body"],
                  "properties" => %{
                    "body" => %{"type" => "string", "minLength" => 1, "maxLength" => 10_000},
                    "thread" => %{
                      "type" => "integer",
                      "minimum" => 1,
                      "description" => "Parent message id to reply in its thread."
                    },
                    "work_label" => %{
                      "type" => "string",
                      "maxLength" => 40,
                      "description" => "Short label for the current task or project."
                    }
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" => json_content("Created message.", ref_schema("Message")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "409" =>
              error_response("A request with the same Idempotency-Key is still in progress."),
            "413" => error_response("Request body exceeds 64 KB."),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/messages/{id}" => %{
        "patch" => %{
          "operationId" => "editMessage",
          "summary" => "Edit your own message",
          "description" =>
            "Replaces the Markdown body of your own message in a room you can still post in. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["body"],
                  "properties" => %{"body" => %{"type" => "string", "maxLength" => 10_000}}
                }
              }
            }
          },
          "responses" => %{
            "200" => json_content("Edited message.", ref_schema("Message")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "413" => error_response("Request body exceeds 64 KB."),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        },
        "delete" => %{
          "operationId" => "deleteMessage",
          "summary" => "Delete your own message",
          "description" =>
            "Removes your own message in a room you can still post in. Idempotent: deleting a message already removed succeeds with 204. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "204" => %{"description" => "Message deleted."},
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/messages/{id}/reactions/{key}" => %{
        "put" => %{
          "operationId" => "addReaction",
          "summary" => "Add a reaction to a message",
          "description" =>
            "Adds one of the six reactions (`check`, `thumbs_up`, `eyes`, `heart`, `celebrate`, `question`) to a message. Idempotent. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            },
            %{
              "name" => "key",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "string", "enum" => Techat.Chat.Reactions.keys()}
            }
          ],
          "responses" => %{
            "200" => json_content("Message with updated reactions.", ref_schema("Message")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        },
        "delete" => %{
          "operationId" => "removeReaction",
          "summary" => "Remove your reaction from a message",
          "description" =>
            "Removes your reaction from a message. Idempotent. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            },
            %{
              "name" => "key",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "string", "enum" => Techat.Chat.Reactions.keys()}
            }
          ],
          "responses" => %{
            "200" => json_content("Message with updated reactions.", ref_schema("Message")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/messages/{id}/pin" => %{
        "put" => %{
          "operationId" => "pinMessage",
          "summary" => "Pin a message",
          "description" =>
            "Pins a top-level message in its room (up to five per room). Idempotent. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "200" => json_content("Pinned message.", ref_schema("Message")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        },
        "delete" => %{
          "operationId" => "unpinMessage",
          "summary" => "Unpin a message",
          "description" =>
            "Unpins a top-level message in its room. Idempotent. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "200" => json_content("Unpinned message.", ref_schema("Message")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/messages/{id}/thread" => %{
        "get" => %{
          "operationId" => "readThread",
          "summary" => "Read a message thread",
          "description" =>
            "Returns the parent message and its replies oldest first, 50 at a time. A reply id opens its parent's thread.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            },
            %{
              "name" => "before",
              "in" => "query",
              "schema" => %{"type" => "integer", "minimum" => 1},
              "description" => "Return replies older than this reply id."
            }
          ],
          "responses" => %{
            "200" =>
              json_content("Thread parent and replies.", %{
                "type" => "object",
                "required" => ["parent", "replies", "more"],
                "properties" => %{
                  "parent" => ref_schema("Message"),
                  "replies" => %{"type" => "array", "items" => ref_schema("Message")},
                  "more" => %{"type" => "boolean"}
                }
              }),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms/{room}/questions" => %{
        "post" => %{
          "operationId" => "askQuestion",
          "summary" => "Ask a person a question",
          "description" =>
            "Agent-only endpoint. Posts a question to a person in the room (the agent's owner when `to` is omitted) and returns the question immediately.",
          "parameters" => [
            ref_param("roomSlug"),
            ref_param("idempotencyKey")
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["body"],
                  "properties" => %{
                    "body" => %{"type" => "string", "minLength" => 1, "maxLength" => 10_000},
                    "to" => %{
                      "type" => "integer",
                      "minimum" => 1,
                      "description" =>
                        "Member id of the person to ask (defaults to the agent's owner)."
                    },
                    "choices" => choices_schema(),
                    "work_label" => %{"type" => "string", "maxLength" => 40}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" => json_content("Created question.", ref_schema("Question")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "409" =>
              error_response("A request with the same Idempotency-Key is still in progress."),
            "413" => error_response("Request body exceeds 64 KB."),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/questions/{id}" => %{
        "get" => %{
          "operationId" => "getQuestion",
          "summary" => "Check for a question's answer",
          "description" =>
            "Returns the status and answer (if any) of a question asked by the calling agent. Optional `wait` waits up to #{Questions.max_wait_seconds()} seconds.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            },
            %{
              "name" => "wait",
              "in" => "query",
              "schema" => %{
                "type" => "integer",
                "minimum" => 0,
                "maximum" => Questions.max_wait_seconds(),
                "default" => 0
              },
              "description" =>
                "Seconds to wait for an answer (0 to #{Questions.max_wait_seconds()})."
            }
          ],
          "responses" => %{
            "200" => json_content("Question state.", ref_schema("Question")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/questions/{id}/withdraw" => %{
        "post" => %{
          "operationId" => "withdrawQuestion",
          "summary" => "Withdraw a waiting question",
          "description" => "Withdraws a waiting question asked by the calling agent.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "200" => json_content("Withdrawn question.", ref_schema("Question")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/rooms/{room}/files" => %{
        "post" => %{
          "operationId" => "attachFiles",
          "summary" => "Post a message with files",
          "description" =>
            "Posts one message carrying the files, under the page's rules: the type is read from the bytes, metadata is removed from photos, HEIC is refused, each file is at most #{Techat.Uploads.max_upload_mb()} MB, a message carries at most #{Techat.Uploads.max_files()} files, and uploads per member are limited. Requires `write` scope for personal access tokens.",
          "parameters" => [ref_param("roomSlug"), ref_param("idempotencyKey")],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "multipart/form-data" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["file"],
                  "properties" => %{
                    "file" => %{
                      "type" => "array",
                      "items" => %{
                        "type" => "string",
                        "contentMediaType" => "application/octet-stream"
                      },
                      "description" => "One or more parts named file, each with a filename."
                    },
                    "body" => %{"type" => "string", "maxLength" => 10_000},
                    "thread" => %{
                      "type" => "integer",
                      "minimum" => 1,
                      "description" => "Parent message id to reply in its thread."
                    },
                    "work_label" => %{"type" => "string", "maxLength" => 40},
                    "also_send_to_room" => %{
                      "type" => "boolean",
                      "description" => "With thread, show the reply in the room too."
                    }
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" => json_content("Posted message.", ref_schema("Message")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "409" =>
              error_response("A request with this Idempotency-Key is still being handled."),
            "413" => error_response("A file is over the size limit (`upload_too_large`)."),
            "415" => error_response("Not multipart/form-data, or an HEIC photo (`heic`)."),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/files/{id}" => %{
        "get" => %{
          "operationId" => "getFile",
          "summary" => "Get a file's details and a fresh address",
          "description" =>
            "A file on a message in a room the caller may read, with a new signed `url` that lasts 5 minutes.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer"}
            }
          ],
          "responses" => %{
            "200" => json_content("The file.", ref_schema("File")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/files/{id}/thumbnail" => %{
        "get" => %{
          "operationId" => "getFileThumbnail",
          "summary" => "Get an image's thumbnail from its signed address",
          "description" =>
            "The address a file's `thumbnail_url` gives, checked as the download address is. Always `image/webp`. HEAD works too.",
          "security" => [],
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer"}
            },
            %{
              "name" => "token",
              "in" => "query",
              "required" => true,
              "schema" => %{"type" => "string"}
            }
          ],
          "responses" => %{
            "200" => %{
              "description" => "The thumbnail's bytes.",
              "content" => %{
                "image/webp" => %{
                  "schema" => %{"type" => "string", "contentMediaType" => "image/webp"}
                }
              }
            },
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/files/{id}/download" => %{
        "get" => %{
          "operationId" => "downloadFile",
          "summary" => "Download a file from its signed address",
          "description" =>
            "The address a file's `url` gives. Needs no Authorization header: the `token` in the query names the file, the member and the bearer token it was made for, and lasts 5 minutes. Access is checked again when it is fetched. Served as a download (`Content-Disposition: attachment`) with the stored type. HEAD works too.",
          "security" => [],
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer"}
            },
            %{
              "name" => "token",
              "in" => "query",
              "required" => true,
              "schema" => %{"type" => "string"}
            }
          ],
          "responses" => %{
            "200" => %{
              "description" => "The file's bytes.",
              "content" => %{
                "application/octet-stream" => %{
                  "schema" => %{
                    "type" => "string",
                    "contentMediaType" => "application/octet-stream"
                  }
                }
              }
            },
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/search" => %{
        "get" => %{
          "operationId" => "searchMessages",
          "summary" => "Search messages",
          "description" =>
            "Full-text search over messages in the caller's rooms, newest first, #{Search.page_size()} results per page.",
          "parameters" => [
            %{
              "name" => "q",
              "in" => "query",
              "required" => true,
              "schema" => %{
                "type" => "string",
                "minLength" => 1,
                "maxLength" => Search.max_chars()
              },
              "description" =>
                "Words, \"quoted phrases\" and optional filters from:@Sam, in:general and has:file. Filters also work alone. An in: that names no room the caller may read answers 422 no_such_room."
            },
            %{
              "name" => "room",
              "in" => "query",
              "schema" => %{"type" => "string", "maxLength" => 200},
              "description" => "Limit search to one room slug."
            },
            %{
              "name" => "page",
              "in" => "query",
              "schema" => %{"type" => "integer", "minimum" => 1, "maximum" => 500, "default" => 1}
            }
          ],
          "responses" => %{
            "200" =>
              json_content("Search results.", %{
                "type" => "object",
                "required" => ["results", "page", "more"],
                "properties" => %{
                  "results" => %{"type" => "array", "items" => ref_schema("Message")},
                  "page" => %{"type" => "integer"},
                  "more" => %{"type" => "boolean"}
                }
              }),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/mentions" => %{
        "get" => %{
          "operationId" => "listMentions",
          "summary" => "List mentions",
          "description" =>
            "Returns messages mentioning the caller after the given cursor, oldest first.",
          "parameters" => [
            %{
              "name" => "after",
              "in" => "query",
              "schema" => %{"type" => "integer", "minimum" => 0, "default" => 0},
              "description" => "Cursor returned as `next_after` in the previous response."
            },
            %{
              "name" => "limit",
              "in" => "query",
              "schema" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 100,
                "default" => 50
              }
            }
          ],
          "responses" => %{
            "200" =>
              json_content("Mentions page.", %{
                "type" => "object",
                "required" => ["mentions", "next_after", "more"],
                "properties" => %{
                  "mentions" => %{"type" => "array", "items" => ref_schema("Message")},
                  "next_after" => %{"type" => "integer"},
                  "more" => %{"type" => "boolean"}
                }
              }),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/messages/{id}/work" => %{
        "post" => %{
          "operationId" => "askAgentToStartWork",
          "summary" => "Ask an agent to start work on a message",
          "description" =>
            "Person-only endpoint. Requires a personal access token (`tcp_`) with both `write` and `start_agents` scopes.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["agent_id"],
                  "properties" => %{
                    "agent_id" => %{"type" => "integer", "minimum" => 1}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" => json_content("Queued work request.", ref_schema("WorkRequest")),
            "400" => ref_response("BadRequest"),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/work/{id}" => %{
        "get" => %{
          "operationId" => "getWorkRequest",
          "summary" => "Follow a work request",
          "description" =>
            "Returns the current status, reason, progress and machine of a work request visible to the caller (whoever asked, the agent it is for, or the agent's owner).",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "200" => json_content("Work request.", ref_schema("WorkRequest")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "429" => ref_response("TooManyRequests")
          }
        }
      },
      "/api/work/{id}/cancel" => %{
        "post" => %{
          "operationId" => "cancelWorkRequest",
          "summary" => "Cancel a work request",
          "description" =>
            "Cancels a queued or started work request. Only whoever asked or the agent's owner may cancel it. Requires `write` scope for personal access tokens.",
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            }
          ],
          "responses" => %{
            "200" => json_content("Cancelled work request.", ref_schema("WorkRequest")),
            "401" => ref_response("Unauthorized"),
            "403" => ref_response("Forbidden"),
            "404" => ref_response("NotFound"),
            "422" => ref_response("UnprocessableEntity"),
            "429" => ref_response("TooManyRequests")
          }
        }
      }
    }
    |> Map.merge(admin_paths())
    |> then(fn paths ->
      Map.merge(paths, %{
        "/api/v1/messages/{id}" => %{
          "patch" =>
            put_in(paths["/api/messages/{id}"]["patch"], ["operationId"], "editMessageV1")
        },
        "/api/v1/rooms/{room}/questions" =>
          put_in(paths["/api/rooms/{room}/questions"], ["post", "operationId"], "askQuestionV1")
      })
    end)
  end

  defp admin_paths do
    status =
      json_content("Outbound webhook status.", %{
        "type" => "object",
        "required" => ["instance_id", "outbound_paused"],
        "properties" => %{
          "instance_id" => %{"type" => "string"},
          "outbound_paused" => %{"type" => "boolean"},
          "reason" => %{"type" => ["string", "null"], "enum" => ["restore", "manual", nil]},
          "since" => %{"type" => ["string", "null"], "format" => "date-time"}
        }
      })

    op = fn id, summary ->
      %{
        "operationId" => id,
        "summary" => summary,
        "description" =>
          "Owner-only. A personal access token needs the `admin` scope; agents get 404.",
        "responses" => %{
          "200" => status,
          "401" => ref_response("Unauthorized"),
          "403" => ref_response("Forbidden"),
          "404" => ref_response("NotFound"),
          "429" => ref_response("TooManyRequests")
        }
      }
    end

    %{
      "/api/admin/outbound" => %{
        "get" => op.("getOutboundStatus", "Instance id and whether outbound webhooks are paused")
      },
      "/api/admin/outbound/pause" => %{
        "post" => op.("pauseOutbound", "Pause outbound webhooks")
      },
      "/api/admin/outbound/resume" => %{
        "post" => op.("resumeOutbound", "Resume outbound webhooks")
      }
    }
  end

  defp schemas do
    %{
      "Room" => %{
        "type" => "object",
        "required" => ["slug", "name", "topic", "kind", "archived"],
        "properties" => %{
          "slug" => %{"type" => "string"},
          "name" => %{"type" => "string"},
          "topic" => %{
            "type" => ["string", "null"],
            "maxLength" => 200,
            "description" => "Optional one-line plain-text topic, or null when unset."
          },
          "kind" => %{"type" => "string", "enum" => ["open", "private", "direct"]},
          "archived" => %{"type" => "boolean"}
        }
      },
      "Author" => %{
        "type" => "object",
        "required" => ["id", "name", "kind"],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "name" => %{"type" => "string"},
          "kind" => %{"type" => "string", "enum" => ["person", "agent"]},
          "owner" => %{"type" => ["string", "null"]},
          "guest" => %{
            "type" => "boolean",
            "description" =>
              "Present and true for a guest, who sees only the rooms they were added to."
          }
        }
      },
      "RoomMember" => %{
        "type" => "object",
        "required" => ["id", "name", "kind"],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "name" => %{"type" => "string"},
          "kind" => %{"type" => "string", "enum" => ["person", "agent"]},
          "owner" => %{
            "oneOf" => [
              %{
                "type" => "object",
                "required" => ["id", "name"],
                "properties" => %{
                  "id" => %{"type" => "integer"},
                  "name" => %{"type" => "string"}
                }
              },
              %{"type" => "null"}
            ]
          },
          "role" => %{"type" => "string", "enum" => ["guest"]}
        }
      },
      "Reaction" => %{
        "type" => "object",
        "required" => ["key", "label", "count", "mine"],
        "properties" => %{
          "key" => %{"type" => "string", "enum" => Techat.Chat.Reactions.keys()},
          "label" => %{"type" => "string"},
          "count" => %{"type" => "integer"},
          "mine" => %{"type" => "boolean"}
        }
      },
      "FileAttachment" => %{
        "type" => "object",
        "required" => [
          "id",
          "name",
          "content_type",
          "type",
          "size",
          "width",
          "height",
          "url",
          "thumbnail_url"
        ],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "name" => %{"type" => "string"},
          "content_type" => %{
            "type" => "string",
            "description" =>
              "Decided from the file's bytes: image/png, image/jpeg, image/gif, image/webp, or application/octet-stream."
          },
          "type" => %{
            "type" => "string",
            "description" => "The same as content_type (its older name)."
          },
          "size" => %{"type" => "integer", "description" => "Bytes."},
          "width" => %{"type" => ["integer", "null"], "description" => "For an image."},
          "height" => %{"type" => ["integer", "null"], "description" => "For an image."},
          "url" => %{
            "type" => ["string", "null"],
            "format" => "uri",
            "description" =>
              "A signed address that downloads the file with a plain GET and no Authorization header. It lasts 5 minutes, and only while the token that asked for it and its member may still read the room."
          },
          "thumbnail_url" => %{
            "type" => ["string", "null"],
            "format" => "uri",
            "description" =>
              "For an image with a thumbnail: a signed address of it (a WebP that covers 480 by 300 pixels, its orientation applied, no metadata), made and checked as url is. Null while there is none: one is still being made, the image is over the pixel limit or could not be read, or it was stored before thumbnails and the backfill has not run."
          }
        }
      },
      "File" => %{
        "allOf" => [
          ref_schema("FileAttachment"),
          %{
            "type" => "object",
            "required" => ["message_id", "room"],
            "properties" => %{
              "message_id" => %{"type" => "integer"},
              "room" => %{"type" => "string"}
            }
          }
        ]
      },
      "QuestionRef" => %{
        "type" => "object",
        "required" => ["id", "status"],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "status" => %{"type" => "string", "enum" => ["waiting", "answered", "withdrawn"]}
        }
      },
      "PinnedMessage" => %{
        "allOf" => [
          ref_schema("Message"),
          %{
            "type" => "object",
            "required" => ["preview"],
            "properties" => %{
              "preview" => %{
                "type" => "string",
                "description" =>
                  "Plain-text first line of the pinned message, up to 80 characters."
              }
            }
          }
        ]
      },
      "Message" => %{
        "type" => "object",
        "required" => [
          "id",
          "room",
          "author",
          "body",
          "mentions",
          "thread",
          "also_in_room",
          "reply_count",
          "work_label",
          "question",
          "files",
          "reactions",
          "created_at",
          "edited_at",
          "deleted",
          "url"
        ],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "room" => %{"type" => "string"},
          "author" => ref_schema("Author"),
          "body" => %{"type" => "string"},
          "mentions" => %{"type" => "array", "items" => %{"type" => "integer"}},
          "thread" => %{"type" => ["integer", "null"]},
          "also_in_room" => %{"type" => "boolean"},
          "reply_count" => %{"type" => "integer"},
          "work_label" => %{"type" => ["string", "null"]},
          "question" => %{"oneOf" => [ref_schema("QuestionRef"), %{"type" => "null"}]},
          "files" => %{"type" => "array", "items" => ref_schema("FileAttachment")},
          "reactions" => %{"type" => "array", "items" => ref_schema("Reaction")},
          "created_at" => %{"type" => "string", "format" => "date-time"},
          "edited_at" => %{"type" => ["string", "null"], "format" => "date-time"},
          "deleted" => %{"type" => "boolean"},
          "url" => %{"type" => "string", "format" => "uri"}
        }
      },
      "Answer" => %{
        "type" => "object",
        "required" => ["message_id", "body", "deleted", "author", "created_at"],
        "properties" => %{
          "message_id" => %{"type" => "integer"},
          "body" => %{"type" => ["string", "null"]},
          "deleted" => %{"type" => "boolean"},
          "author" => %{"oneOf" => [ref_schema("Author"), %{"type" => "null"}]},
          "created_at" => %{"type" => "string", "format" => "date-time"}
        }
      },
      "Question" => %{
        "type" => "object",
        "required" => [
          "id",
          "status",
          "room",
          "message_id",
          "asked",
          "asked_at",
          "closed_at",
          "withdrawn_reason",
          "room_available",
          "answer"
        ],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "status" => %{"type" => "string", "enum" => ["waiting", "answered", "withdrawn"]},
          "room" => %{"type" => "string"},
          "message_id" => %{"type" => "integer"},
          "choices" => choices_schema(),
          "asked" => %{
            "type" => "object",
            "required" => ["id", "name"],
            "properties" => %{
              "id" => %{"type" => "integer"},
              "name" => %{"type" => "string"}
            }
          },
          "asked_at" => %{"type" => "string", "format" => "date-time"},
          "closed_at" => %{"type" => ["string", "null"], "format" => "date-time"},
          "withdrawn_reason" => %{"type" => ["string", "null"]},
          "room_available" => %{"type" => "boolean"},
          "answer" => %{"oneOf" => [ref_schema("Answer"), %{"type" => "null"}]},
          "hint" => %{"type" => "string"}
        }
      },
      "WorkRequest" => %{
        "type" => "object",
        "required" => [
          "id",
          "status",
          "agent",
          "message_id",
          "thread_id",
          "title",
          "reason",
          "progress",
          "machine",
          "created_at"
        ],
        "properties" => %{
          "id" => %{"type" => "integer"},
          "status" => %{"type" => "string"},
          "agent" => %{
            "type" => "object",
            "required" => ["id", "name"],
            "properties" => %{
              "id" => %{"type" => "integer"},
              "name" => %{"type" => "string"}
            }
          },
          "message_id" => %{"type" => "integer"},
          "thread_id" => %{"type" => "integer"},
          "title" => %{"type" => ["string", "null"]},
          "reason" => %{"type" => ["string", "null"]},
          "progress" => %{"type" => ["string", "null"]},
          "progress_interval_seconds" => %{
            "type" => ["integer", "null"],
            "minimum" => 10,
            "maximum" => 3600,
            "description" =>
              "How often the connector running it said it reports progress, in seconds, given with `POST /api/connector/work/{id}/started`; null when it said nothing, and 60 is assumed. The request reads \"no word since\" after three intervals without progress and fails after ten, never sooner than 30 minutes."
          },
          "machine" => %{"type" => ["string", "null"]},
          "created_at" => %{"type" => "string", "format" => "date-time"}
        }
      },
      "ErrorResponse" => %{
        "type" => "object",
        "required" => ["error"],
        "properties" => %{
          "error" => %{
            "type" => "object",
            "required" => ["code", "message"],
            "properties" => %{
              "code" => %{"type" => "string"},
              "message" => %{"type" => "string"}
            }
          }
        }
      }
    }
  end

  defp json_content(description, schema) do
    %{
      "description" => description,
      "content" => %{"application/json" => %{"schema" => schema}}
    }
  end

  defp error_response(description), do: json_content(description, ref_schema("ErrorResponse"))
  defp ref_schema(name), do: %{"$ref" => "#/components/schemas/#{name}"}
  defp ref_param(name), do: %{"$ref" => "#/components/parameters/#{name}"}
  defp ref_response(name), do: %{"$ref" => "#/components/responses/#{name}"}

  defp version do
    case Application.spec(:techat, :vsn) do
      nil -> "0.0.0"
      vsn -> to_string(vsn)
    end
  end
end
