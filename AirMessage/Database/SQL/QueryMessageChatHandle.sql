SELECT
    message.ROWID AS "message.ROWID",
    message.guid AS "message.guid",
    message.date AS "message.date",
    message.item_type AS "message.item_type",
    message.group_action_type AS "message.group_action_type",
    message.attributedBody AS "message.attributedBody",
    message.text AS "message.text",
    message.subject AS "message.subject",
    message.error AS "message.error",
    message.date_read AS "message.date_read",
    message.is_from_me AS "message.is_from_me",
    message.group_title AS "message.group_title",
    message.is_sent AS "message.is_sent",
    message.is_read AS "message.is_read",
    message.is_delivered AS "message.is_delivered",
    message.expressive_send_style_id AS "message.expressive_send_style_id",
    message.associated_message_guid AS "message.associated_message_guid",
    message.associated_message_type AS "message.associated_message_type",
    message.associated_message_range_location AS "message.associated_message_range_location",
    sender_handle.id AS "sender_handle.id",
    other_handle.id AS "other_handle.id",
    chat.guid AS "chat.guid"
FROM message
    JOIN chat_message_join ON message.ROWID = chat_message_join.message_id
    JOIN chat ON chat_message_join.chat_id = chat.ROWID
    LEFT JOIN handle AS sender_handle ON message.handle_id = sender_handle.ROWID
    LEFT JOIN handle AS other_handle ON message.other_handle = other_handle.ROWID
